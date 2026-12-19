-- ============================================================================
-- Migration: 20261220030000_staff_universal_search.sql
-- Description: Adds read-only staff universal filter & sort RPC
--              public.staff_universal_search(uuid, jsonb) supporting both
--              'households' and 'members' views with strict role authorization,
--              allowlisted sorting, pagination, safe ILIKE escaping, and
--              performance indexes. Never exposes houses.pin or auth tables.
-- ============================================================================

begin;

-- 1. Supporting indexes for fast filtering
create index if not exists idx_house_details_house_type
  on public.house_details (house_type);

create index if not exists idx_house_details_ration_card_type
  on public.house_details (ration_card_type);

create index if not exists idx_house_details_ward_number
  on public.house_details (mahall_ward_number);

create index if not exists idx_members_relation
  on public.members (relation);

create index if not exists idx_members_education
  on public.members (education);

create index if not exists idx_members_occupation
  on public.members (occupation);

create index if not exists idx_members_blood_group
  on public.members (blood_group);

create index if not exists idx_members_is_bedridden_true
  on public.members (house_id) where is_bedridden is true;

create index if not exists idx_members_has_cancer_true
  on public.members (house_id) where has_cancer is true;

create index if not exists idx_members_has_kidney_disease_true
  on public.members (house_id) where has_kidney_disease is true;

create index if not exists idx_members_has_disability_over_40_true
  on public.members (house_id) where has_disability_over_40_percent is true;

create index if not exists idx_members_has_other_health_true
  on public.members (house_id) where has_other_health_condition is true;

create index if not exists idx_members_is_orphan_under_18_true
  on public.members (house_id) where is_orphan_under_18 is true;

create index if not exists idx_members_blood_donation_true
  on public.members (house_id) where interested_in_blood_donation is true;

create index if not exists idx_members_exam_training_true
  on public.members (house_id) where wants_competitive_exam_training is true;

-- 2. Admin & Committee read-only Universal Filter & Sort RPC
create or replace function public.staff_universal_search(
  p_staff_user_id uuid,
  p_filters jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff record;
  v_filters jsonb;
  v_today date;

  -- View mode, pagination, sort
  v_view_mode text;
  v_sort_by text;
  v_limit integer;
  v_offset integer;
  v_raw_limit text;
  v_raw_offset text;

  -- Search
  v_search text;
  v_search_like text := null;

  -- Household filters
  v_status_scope text;
  v_ward text;
  v_locality text;
  v_house_type text;
  v_ration_card_type text;
  v_father_alive boolean := null;
  v_min_members integer := null;
  v_max_members integer := null;

  -- Member filters
  v_relation text;
  v_gender text;
  v_marital_status text;
  v_unmarried_after_30 text;
  v_education text;
  v_education_status text;
  v_madrasa_education text;
  v_madrasa_like text := null;
  v_occupation text;
  v_blood_group text;
  v_min_age integer := null;
  v_max_age integer := null;

  v_is_bedridden boolean := null;
  v_has_cancer boolean := null;
  v_has_kidney_disease boolean := null;
  v_has_disability_over_40 boolean := null;
  v_has_other_health_condition boolean := null;
  v_is_orphan_under_18 boolean := null;
  v_interested_in_blood_donation boolean := null;
  v_wants_competitive_exam_training boolean := null;
  v_any_health_condition boolean := null;

  v_has_member_filter boolean := false;

  -- Outputs
  v_total_houses bigint := 0;
  v_total_members bigint := 0;
  v_total_count bigint := 0;
  v_items jsonb := '[]'::jsonb;
  v_has_more boolean := false;
begin
  if p_staff_user_id is null then
    raise exception 'Unauthorized' using errcode = '42501';
  end if;

  select cm.id, cm.role, cm.is_active
    into v_staff
    from public.committee_members as cm
   where cm.user_id = p_staff_user_id
   limit 1;

  if not found or
     coalesce(v_staff.is_active, false) is false or
     v_staff.role not in ('admin', 'committee') then
    raise exception 'Forbidden: active Admin or Committee account required'
      using errcode = '42501';
  end if;

  if p_filters is null or pg_catalog.jsonb_typeof(p_filters) <> 'object' then
    v_filters := '{}'::jsonb;
  else
    v_filters := p_filters;
  end if;

  v_today := (pg_catalog.timezone('Asia/Kolkata', pg_catalog.now()))::date;

  -- View mode
  v_view_mode := pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'view_mode', 'households')));
  if v_view_mode not in ('households', 'members') then
    v_view_mode := 'households';
  end if;

  -- Pagination
  v_raw_limit := v_filters ->> 'limit';
  if pg_catalog.jsonb_typeof(v_filters -> 'limit') = 'number' and v_raw_limit ~ '^[0-9]+$' then
    v_limit := greatest(1, least(v_raw_limit::integer, 500));
  else
    v_limit := 50;
  end if;

  v_raw_offset := v_filters ->> 'offset';
  if pg_catalog.jsonb_typeof(v_filters -> 'offset') = 'number' and v_raw_offset ~ '^[0-9]+$' then
    v_offset := greatest(0, v_raw_offset::integer);
  else
    v_offset := 0;
  end if;

  -- Sort allowlist
  v_sort_by := pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'sort_by', 'house_number_asc')));
  if v_view_mode = 'households' then
    if v_sort_by not in (
      'house_number_asc',
      'house_number_desc',
      'ward_asc',
      'head_name_asc',
      'head_name_desc',
      'member_count_desc',
      'member_count_asc',
      'created_at_desc'
    ) then
      v_sort_by := 'house_number_asc';
    end if;
  else
    if v_sort_by not in (
      'house_number_asc',
      'house_number_desc',
      'name_asc',
      'name_desc',
      'age_asc',
      'age_desc',
      'ward_asc',
      'created_at_desc'
    ) then
      v_sort_by := 'house_number_asc';
    end if;
  end if;

  -- Search term with safe LIKE escaping
  v_search := nullif(pg_catalog.btrim(coalesce(v_filters ->> 'search', '')), '');
  if v_search is not null then
    v_search := pg_catalog.left(v_search, 120);
    v_search_like := '%' ||
      pg_catalog.replace(
        pg_catalog.replace(
          pg_catalog.replace(v_search, '\', '\\'),
          '%', '\%'
        ),
        '_', '\_'
      ) || '%';
  end if;

  -- Household filters
  v_status_scope := pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'status_scope', 'all_active')));
  if v_status_scope not in ('all_active', 'incomplete', 'pending', 'approved', 'unclaimed', 'all') then
    v_status_scope := 'all_active';
  end if;

  v_ward := nullif(pg_catalog.btrim(coalesce(v_filters ->> 'ward', '')), '');
  v_locality := nullif(pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'locality', ''))), '');
  v_house_type := nullif(pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'house_type', ''))), '');
  v_ration_card_type := nullif(pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'ration_card_type', ''))), '');

  if pg_catalog.jsonb_typeof(v_filters -> 'father_alive') = 'boolean' then
    v_father_alive := (v_filters ->> 'father_alive')::boolean;
  end if;

  if pg_catalog.jsonb_typeof(v_filters -> 'min_members') = 'number'
     and (v_filters ->> 'min_members') ~ '^[0-9]+$' then
    v_min_members := (v_filters ->> 'min_members')::integer;
  end if;

  if pg_catalog.jsonb_typeof(v_filters -> 'max_members') = 'number'
     and (v_filters ->> 'max_members') ~ '^[0-9]+$' then
    v_max_members := (v_filters ->> 'max_members')::integer;
  end if;

  -- Member text filters
  v_relation := nullif(pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'relation', ''))), '');
  v_gender := nullif(pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'gender', ''))), '');
  v_marital_status := nullif(pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'marital_status', ''))), '');
  v_unmarried_after_30 := nullif(pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'unmarried_after_30', ''))), '');
  v_education := nullif(pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'education', ''))), '');
  v_education_status := nullif(pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'education_status', ''))), '');
  v_occupation := nullif(pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'occupation', ''))), '');
  v_blood_group := nullif(pg_catalog.lower(pg_catalog.btrim(coalesce(v_filters ->> 'blood_group', ''))), '');

  v_madrasa_education := nullif(pg_catalog.btrim(coalesce(v_filters ->> 'madrasa_education', '')), '');
  if v_madrasa_education is not null and v_madrasa_education <> '__ANY__' then
    v_madrasa_education := pg_catalog.left(v_madrasa_education, 100);
    v_madrasa_like := '%' ||
      pg_catalog.replace(
        pg_catalog.replace(
          pg_catalog.replace(v_madrasa_education, '\', '\\'),
          '%', '\%'
        ),
        '_', '\_'
      ) || '%';
  end if;

  if pg_catalog.jsonb_typeof(v_filters -> 'min_age') = 'number'
     and (v_filters ->> 'min_age') ~ '^[0-9]+$' then
    v_min_age := (v_filters ->> 'min_age')::integer;
  end if;

  if pg_catalog.jsonb_typeof(v_filters -> 'max_age') = 'number'
     and (v_filters ->> 'max_age') ~ '^[0-9]+$' then
    v_max_age := (v_filters ->> 'max_age')::integer;
  end if;

  -- Member boolean filters
  if pg_catalog.jsonb_typeof(v_filters -> 'is_bedridden') = 'boolean' then
    v_is_bedridden := (v_filters ->> 'is_bedridden')::boolean;
  end if;
  if pg_catalog.jsonb_typeof(v_filters -> 'has_cancer') = 'boolean' then
    v_has_cancer := (v_filters ->> 'has_cancer')::boolean;
  end if;
  if pg_catalog.jsonb_typeof(v_filters -> 'has_kidney_disease') = 'boolean' then
    v_has_kidney_disease := (v_filters ->> 'has_kidney_disease')::boolean;
  end if;
  if pg_catalog.jsonb_typeof(v_filters -> 'has_disability_over_40_percent') = 'boolean' then
    v_has_disability_over_40 := (v_filters ->> 'has_disability_over_40_percent')::boolean;
  end if;
  if pg_catalog.jsonb_typeof(v_filters -> 'has_other_health_condition') = 'boolean' then
    v_has_other_health_condition := (v_filters ->> 'has_other_health_condition')::boolean;
  end if;
  if pg_catalog.jsonb_typeof(v_filters -> 'is_orphan_under_18') = 'boolean' then
    v_is_orphan_under_18 := (v_filters ->> 'is_orphan_under_18')::boolean;
  end if;
  if pg_catalog.jsonb_typeof(v_filters -> 'interested_in_blood_donation') = 'boolean' then
    v_interested_in_blood_donation := (v_filters ->> 'interested_in_blood_donation')::boolean;
  end if;
  if pg_catalog.jsonb_typeof(v_filters -> 'wants_competitive_exam_training') = 'boolean' then
    v_wants_competitive_exam_training := (v_filters ->> 'wants_competitive_exam_training')::boolean;
  end if;
  if pg_catalog.jsonb_typeof(v_filters -> 'any_health_condition') = 'boolean' then
    v_any_health_condition := (v_filters ->> 'any_health_condition')::boolean;
  end if;

  v_has_member_filter :=
    v_relation is not null or
    v_gender is not null or
    v_marital_status is not null or
    v_unmarried_after_30 is not null or
    v_education is not null or
    v_education_status is not null or
    v_madrasa_education is not null or
    v_occupation is not null or
    v_blood_group is not null or
    v_min_age is not null or
    v_max_age is not null or
    v_is_bedridden is not null or
    v_has_cancer is not null or
    v_has_kidney_disease is not null or
    v_has_disability_over_40 is not null or
    v_has_other_health_condition is not null or
    v_is_orphan_under_18 is not null or
    v_interested_in_blood_donation is not null or
    v_wants_competitive_exam_training is not null or
    (v_any_health_condition is true);

  if v_view_mode = 'households' then
    with
      house_base as (
        select
          h.id,
          h.mahall_house_number,
          h.status,
          coalesce(h.is_approved, false) as is_approved,
          h.claimed_at,
          h.created_at,
          hd.house_name,
          hd.head_name,
          hd.father_name,
          hd.father_alive,
          coalesce(
            nullif(pg_catalog.btrim(hd.mahall_ward_number::text), ''),
            nullif(pg_catalog.btrim(h.mahall_ward_number::text), '')
          ) as mahall_ward_number,
          coalesce(
            nullif(pg_catalog.btrim(hd.locality), ''),
            nullif(pg_catalog.btrim(h.locality), '')
          ) as locality,
          coalesce(
            nullif(pg_catalog.btrim(hd.phone_number), ''),
            nullif(pg_catalog.btrim(h.phone_number), '')
          ) as phone_number,
          hd.whatsapp_number,
          hd.house_type,
          hd.ration_card_type,
          hd.expected_member_count,
          coalesce(mc.actual_member_count, 0)::integer as actual_member_count,
          nullif(pg_catalog.regexp_replace(coalesce(h.mahall_house_number, ''), '[^0-9]', '', 'g'), '')::numeric as house_num_sort,
          (
            v_search_like is not null and (
              coalesce(h.mahall_house_number, '') ilike v_search_like escape '\' or
              coalesce(hd.house_name, '') ilike v_search_like escape '\' or
              coalesce(hd.head_name, '') ilike v_search_like escape '\' or
              coalesce(hd.father_name, '') ilike v_search_like escape '\' or
              coalesce(hd.phone_number, h.phone_number, '') ilike v_search_like escape '\' or
              coalesce(hd.whatsapp_number, '') ilike v_search_like escape '\' or
              coalesce(hd.locality, h.locality, '') ilike v_search_like escape '\'
            )
          ) as house_matches_search
        from public.houses as h
        left join lateral (
          select
            hd1.house_name,
            hd1.head_name,
            hd1.father_name,
            hd1.father_alive,
            hd1.mahall_ward_number,
            hd1.locality,
            hd1.phone_number,
            hd1.whatsapp_number,
            hd1.house_type,
            hd1.ration_card_type,
            hd1.expected_member_count
          from public.house_details as hd1
          where hd1.house_id = h.id
          order by hd1.created_at asc nulls last, hd1.id asc
          limit 1
        ) as hd on true
        left join lateral (
          select count(*)::integer as actual_member_count
          from public.members as m0
          where m0.house_id = h.id
        ) as mc on true
      ),
      house_filtered as (
        select hb.*
        from house_base as hb
        where (
          case v_status_scope
            when 'all_active' then hb.status in ('draft', 'pending', 'approved')
            when 'incomplete' then hb.status = 'draft'
            when 'pending' then hb.status = 'pending' and hb.is_approved is false
            when 'approved' then hb.status = 'approved' and hb.is_approved is true
            when 'unclaimed' then hb.status = 'unclaimed'
            else true
          end
        )
        and (v_ward is null or hb.mahall_ward_number = v_ward)
        and (v_locality is null or pg_catalog.lower(coalesce(hb.locality, '')) = v_locality)
        and (v_house_type is null or pg_catalog.lower(pg_catalog.btrim(coalesce(hb.house_type, ''))) = v_house_type)
        and (v_ration_card_type is null or pg_catalog.lower(pg_catalog.btrim(coalesce(hb.ration_card_type, ''))) = v_ration_card_type)
        and (v_father_alive is null or hb.father_alive is not distinct from v_father_alive)
        and (v_min_members is null or hb.actual_member_count >= v_min_members)
        and (v_max_members is null or hb.actual_member_count <= v_max_members)
      ),
      member_eval as (
        select
          m.house_id,
          count(*)::integer as matching_member_count
        from public.members as m
        join house_filtered as hf on hf.id = m.house_id
        cross join lateral (
          select
            case
              when m.date_of_birth is not null and m.date_of_birth <= v_today then
                pg_catalog.date_part('year', pg_catalog.age(v_today, m.date_of_birth))::integer
              else m.age
            end as eff_age,
            (
              v_search_like is not null and (
                coalesce(m.full_name, '') ilike v_search_like escape '\' or
                coalesce(m.education_details, '') ilike v_search_like escape '\' or
                coalesce(m.occupation_details, '') ilike v_search_like escape '\' or
                coalesce(m.madrasa_education, '') ilike v_search_like escape '\' or
                coalesce(m.other_health_condition_details, '') ilike v_search_like escape '\' or
                coalesce(m.disease, '') ilike v_search_like escape '\' or
                coalesce(m.remarks, '') ilike v_search_like escape '\'
              )
            ) as member_matches_search
        ) as calc
        where (
          v_relation is null or (
            case
              when v_relation = 'other' then
                pg_catalog.lower(pg_catalog.btrim(coalesce(m.relation, ''))) = 'other' or (
                  nullif(pg_catalog.btrim(coalesce(m.relation, '')), '') is not null and
                  pg_catalog.lower(pg_catalog.btrim(m.relation)) not in (
                    'head', 'father', 'mother', 'spouse', 'son', 'daughter', 'brother', 'sister'
                  )
                )
              else pg_catalog.lower(pg_catalog.btrim(coalesce(m.relation, ''))) = v_relation
            end
          )
        )
        and (v_gender is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.gender, ''))) = v_gender)
        and (v_marital_status is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.marital_status, ''))) = v_marital_status)
        and (v_unmarried_after_30 is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.unmarried_after_30, ''))) = v_unmarried_after_30)
        and (v_education is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.education, ''))) = v_education)
        and (v_education_status is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.education_status, ''))) = v_education_status)
        and (v_occupation is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.occupation, ''))) = v_occupation)
        and (v_blood_group is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.blood_group, ''))) = v_blood_group)
        and (
          v_madrasa_education is null or (
            case
              when v_madrasa_education = '__ANY__' then pg_catalog.btrim(coalesce(m.madrasa_education, '')) <> ''
              else coalesce(m.madrasa_education, '') ilike v_madrasa_like escape '\'
            end
          )
        )
        and (v_min_age is null or (calc.eff_age is not null and calc.eff_age >= v_min_age))
        and (v_max_age is null or (calc.eff_age is not null and calc.eff_age <= v_max_age))
        and (v_is_bedridden is null or m.is_bedridden is not distinct from v_is_bedridden)
        and (v_has_cancer is null or m.has_cancer is not distinct from v_has_cancer)
        and (v_has_kidney_disease is null or m.has_kidney_disease is not distinct from v_has_kidney_disease)
        and (v_has_disability_over_40 is null or m.has_disability_over_40_percent is not distinct from v_has_disability_over_40)
        and (v_has_other_health_condition is null or m.has_other_health_condition is not distinct from v_has_other_health_condition)
        and (v_is_orphan_under_18 is null or m.is_orphan_under_18 is not distinct from v_is_orphan_under_18)
        and (v_interested_in_blood_donation is null or m.interested_in_blood_donation is not distinct from v_interested_in_blood_donation)
        and (v_wants_competitive_exam_training is null or m.wants_competitive_exam_training is not distinct from v_wants_competitive_exam_training)
        and (
          v_any_health_condition is not true or (
            m.is_bedridden is true or
            m.has_cancer is true or
            m.has_kidney_disease is true or
            m.has_disability_over_40_percent is true or
            m.has_other_health_condition is true or
            pg_catalog.btrim(coalesce(m.disease, '')) <> ''
          )
        )
        and (
          v_search_like is null or hf.house_matches_search or calc.member_matches_search
        )
        group by m.house_id
      ),
      matched_houses as (
        select
          hf.*,
          coalesce(me.matching_member_count, 0)::integer as matching_member_count
        from house_filtered as hf
        left join member_eval as me on me.house_id = hf.id
        where (
          case
            when v_has_member_filter then coalesce(me.matching_member_count, 0) > 0
            when v_search_like is not null then hf.house_matches_search or coalesce(me.matching_member_count, 0) > 0
            else true
          end
        )
      ),
      paged as (
        select *
        from matched_houses as mh
        order by
          case when v_sort_by = 'house_number_asc' then mh.house_num_sort end asc nulls last,
          case when v_sort_by = 'house_number_asc' then pg_catalog.lower(coalesce(mh.mahall_house_number, '')) end asc,
          case when v_sort_by = 'house_number_desc' then mh.house_num_sort end desc nulls last,
          case when v_sort_by = 'house_number_desc' then pg_catalog.lower(coalesce(mh.mahall_house_number, '')) end desc,
          case when v_sort_by = 'ward_asc' then mh.mahall_ward_number end asc nulls last,
          case when v_sort_by = 'ward_asc' then mh.house_num_sort end asc nulls last,
          case when v_sort_by = 'head_name_asc' then pg_catalog.lower(coalesce(mh.head_name, '')) end asc nulls last,
          case when v_sort_by = 'head_name_desc' then pg_catalog.lower(coalesce(mh.head_name, '')) end desc nulls last,
          case when v_sort_by = 'member_count_desc' then mh.actual_member_count end desc,
          case when v_sort_by = 'member_count_asc' then mh.actual_member_count end asc,
          case when v_sort_by = 'created_at_desc' then mh.created_at end desc nulls last,
          mh.id asc
        limit v_limit offset v_offset
      )
    select
      (select count(*)::bigint from matched_houses),
      (select coalesce(sum(mh.matching_member_count), 0)::bigint from matched_houses as mh),
      coalesce(
        (
          select pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
              'id', p.id,
              'mahall_house_number', p.mahall_house_number,
              'status', p.status,
              'is_approved', p.is_approved,
              'claimed_at', p.claimed_at,
              'created_at', p.created_at,
              'house_name', p.house_name,
              'head_name', p.head_name,
              'father_name', p.father_name,
              'father_alive', p.father_alive,
              'mahall_ward_number', p.mahall_ward_number,
              'locality', p.locality,
              'phone_number', p.phone_number,
              'whatsapp_number', p.whatsapp_number,
              'house_type', p.house_type,
              'ration_card_type', p.ration_card_type,
              'expected_member_count', p.expected_member_count,
              'actual_member_count', p.actual_member_count,
              'matching_member_count', p.matching_member_count
            )
          )
          from paged as p
        ),
        '[]'::jsonb
      )
    into v_total_houses, v_total_members, v_items;

    v_total_count := coalesce(v_total_houses, 0);
  else
    with
      house_base as (
        select
          h.id,
          h.mahall_house_number,
          h.status,
          coalesce(h.is_approved, false) as is_approved,
          hd.house_name,
          hd.head_name,
          hd.father_name,
          hd.father_alive,
          coalesce(
            nullif(pg_catalog.btrim(hd.mahall_ward_number::text), ''),
            nullif(pg_catalog.btrim(h.mahall_ward_number::text), '')
          ) as mahall_ward_number,
          coalesce(
            nullif(pg_catalog.btrim(hd.locality), ''),
            nullif(pg_catalog.btrim(h.locality), '')
          ) as locality,
          coalesce(
            nullif(pg_catalog.btrim(hd.phone_number), ''),
            nullif(pg_catalog.btrim(h.phone_number), '')
          ) as phone_number,
          hd.whatsapp_number,
          hd.house_type,
          hd.ration_card_type,
          coalesce(mc.actual_member_count, 0)::integer as actual_member_count,
          nullif(pg_catalog.regexp_replace(coalesce(h.mahall_house_number, ''), '[^0-9]', '', 'g'), '')::numeric as house_num_sort,
          (
            v_search_like is not null and (
              coalesce(h.mahall_house_number, '') ilike v_search_like escape '\' or
              coalesce(hd.house_name, '') ilike v_search_like escape '\' or
              coalesce(hd.head_name, '') ilike v_search_like escape '\' or
              coalesce(hd.father_name, '') ilike v_search_like escape '\' or
              coalesce(hd.phone_number, h.phone_number, '') ilike v_search_like escape '\' or
              coalesce(hd.whatsapp_number, '') ilike v_search_like escape '\' or
              coalesce(hd.locality, h.locality, '') ilike v_search_like escape '\'
            )
          ) as house_matches_search
        from public.houses as h
        left join lateral (
          select
            hd1.house_name,
            hd1.head_name,
            hd1.father_name,
            hd1.father_alive,
            hd1.mahall_ward_number,
            hd1.locality,
            hd1.phone_number,
            hd1.whatsapp_number,
            hd1.house_type,
            hd1.ration_card_type
          from public.house_details as hd1
          where hd1.house_id = h.id
          order by hd1.created_at asc nulls last, hd1.id asc
          limit 1
        ) as hd on true
        left join lateral (
          select count(*)::integer as actual_member_count
          from public.members as m0
          where m0.house_id = h.id
        ) as mc on true
      ),
      house_filtered as (
        select hb.*
        from house_base as hb
        where (
          case v_status_scope
            when 'all_active' then hb.status in ('draft', 'pending', 'approved')
            when 'incomplete' then hb.status = 'draft'
            when 'pending' then hb.status = 'pending' and hb.is_approved is false
            when 'approved' then hb.status = 'approved' and hb.is_approved is true
            when 'unclaimed' then hb.status = 'unclaimed'
            else true
          end
        )
        and (v_ward is null or hb.mahall_ward_number = v_ward)
        and (v_locality is null or pg_catalog.lower(coalesce(hb.locality, '')) = v_locality)
        and (v_house_type is null or pg_catalog.lower(pg_catalog.btrim(coalesce(hb.house_type, ''))) = v_house_type)
        and (v_ration_card_type is null or pg_catalog.lower(pg_catalog.btrim(coalesce(hb.ration_card_type, ''))) = v_ration_card_type)
        and (v_father_alive is null or hb.father_alive is not distinct from v_father_alive)
        and (v_min_members is null or hb.actual_member_count >= v_min_members)
        and (v_max_members is null or hb.actual_member_count <= v_max_members)
      ),
      matched_members as (
        select
          m.id,
          m.house_id,
          m.full_name,
          m.relation,
          m.gender,
          m.date_of_birth,
          m.age,
          calc.eff_age as effective_age,
          m.marital_status,
          m.unmarried_after_30,
          m.education,
          m.education_details,
          m.education_status,
          m.madrasa_education,
          m.occupation,
          m.occupation_details,
          m.blood_group,
          m.interested_in_blood_donation,
          m.is_orphan_under_18,
          m.wants_competitive_exam_training,
          m.is_bedridden,
          m.has_cancer,
          m.has_kidney_disease,
          m.has_disability_over_40_percent,
          m.has_other_health_condition,
          m.other_health_condition_details,
          m.disease,
          m.remarks,
          m.created_at,
          hf.mahall_house_number,
          hf.house_num_sort,
          hf.status as house_status,
          hf.is_approved as house_is_approved,
          hf.house_name,
          hf.head_name,
          hf.mahall_ward_number,
          hf.locality,
          hf.phone_number,
          hf.house_type,
          hf.ration_card_type,
          case
            when pg_catalog.lower(pg_catalog.btrim(coalesce(m.relation, ''))) = 'head' then 0
            else 1
          end as head_rank
        from public.members as m
        join house_filtered as hf on hf.id = m.house_id
        cross join lateral (
          select
            case
              when m.date_of_birth is not null and m.date_of_birth <= v_today then
                pg_catalog.date_part('year', pg_catalog.age(v_today, m.date_of_birth))::integer
              else m.age
            end as eff_age,
            (
              v_search_like is not null and (
                coalesce(m.full_name, '') ilike v_search_like escape '\' or
                coalesce(m.education_details, '') ilike v_search_like escape '\' or
                coalesce(m.occupation_details, '') ilike v_search_like escape '\' or
                coalesce(m.madrasa_education, '') ilike v_search_like escape '\' or
                coalesce(m.other_health_condition_details, '') ilike v_search_like escape '\' or
                coalesce(m.disease, '') ilike v_search_like escape '\' or
                coalesce(m.remarks, '') ilike v_search_like escape '\'
              )
            ) as member_matches_search
        ) as calc
        where (
          v_relation is null or (
            case
              when v_relation = 'other' then
                pg_catalog.lower(pg_catalog.btrim(coalesce(m.relation, ''))) = 'other' or (
                  nullif(pg_catalog.btrim(coalesce(m.relation, '')), '') is not null and
                  pg_catalog.lower(pg_catalog.btrim(m.relation)) not in (
                    'head', 'father', 'mother', 'spouse', 'son', 'daughter', 'brother', 'sister'
                  )
                )
              else pg_catalog.lower(pg_catalog.btrim(coalesce(m.relation, ''))) = v_relation
            end
          )
        )
        and (v_gender is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.gender, ''))) = v_gender)
        and (v_marital_status is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.marital_status, ''))) = v_marital_status)
        and (v_unmarried_after_30 is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.unmarried_after_30, ''))) = v_unmarried_after_30)
        and (v_education is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.education, ''))) = v_education)
        and (v_education_status is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.education_status, ''))) = v_education_status)
        and (v_occupation is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.occupation, ''))) = v_occupation)
        and (v_blood_group is null or pg_catalog.lower(pg_catalog.btrim(coalesce(m.blood_group, ''))) = v_blood_group)
        and (
          v_madrasa_education is null or (
            case
              when v_madrasa_education = '__ANY__' then pg_catalog.btrim(coalesce(m.madrasa_education, '')) <> ''
              else coalesce(m.madrasa_education, '') ilike v_madrasa_like escape '\'
            end
          )
        )
        and (v_min_age is null or (calc.eff_age is not null and calc.eff_age >= v_min_age))
        and (v_max_age is null or (calc.eff_age is not null and calc.eff_age <= v_max_age))
        and (v_is_bedridden is null or m.is_bedridden is not distinct from v_is_bedridden)
        and (v_has_cancer is null or m.has_cancer is not distinct from v_has_cancer)
        and (v_has_kidney_disease is null or m.has_kidney_disease is not distinct from v_has_kidney_disease)
        and (v_has_disability_over_40 is null or m.has_disability_over_40_percent is not distinct from v_has_disability_over_40)
        and (v_has_other_health_condition is null or m.has_other_health_condition is not distinct from v_has_other_health_condition)
        and (v_is_orphan_under_18 is null or m.is_orphan_under_18 is not distinct from v_is_orphan_under_18)
        and (v_interested_in_blood_donation is null or m.interested_in_blood_donation is not distinct from v_interested_in_blood_donation)
        and (v_wants_competitive_exam_training is null or m.wants_competitive_exam_training is not distinct from v_wants_competitive_exam_training)
        and (
          v_any_health_condition is not true or (
            m.is_bedridden is true or
            m.has_cancer is true or
            m.has_kidney_disease is true or
            m.has_disability_over_40_percent is true or
            m.has_other_health_condition is true or
            pg_catalog.btrim(coalesce(m.disease, '')) <> ''
          )
        )
        and (
          v_search_like is null or hf.house_matches_search or calc.member_matches_search
        )
      ),
      paged as (
        select *
        from matched_members as mm
        order by
          case when v_sort_by = 'house_number_asc' then mm.house_num_sort end asc nulls last,
          case when v_sort_by = 'house_number_asc' then pg_catalog.lower(coalesce(mm.mahall_house_number, '')) end asc,
          case when v_sort_by = 'house_number_asc' then mm.head_rank end asc,
          case when v_sort_by = 'house_number_asc' then pg_catalog.lower(coalesce(mm.full_name, '')) end asc,
          case when v_sort_by = 'house_number_desc' then mm.house_num_sort end desc nulls last,
          case when v_sort_by = 'house_number_desc' then pg_catalog.lower(coalesce(mm.mahall_house_number, '')) end desc,
          case when v_sort_by = 'house_number_desc' then mm.head_rank end asc,
          case when v_sort_by = 'name_asc' then pg_catalog.lower(coalesce(mm.full_name, '')) end asc nulls last,
          case when v_sort_by = 'name_desc' then pg_catalog.lower(coalesce(mm.full_name, '')) end desc nulls last,
          case when v_sort_by = 'age_asc' then mm.effective_age end asc nulls last,
          case when v_sort_by = 'age_desc' then mm.effective_age end desc nulls last,
          case when v_sort_by = 'ward_asc' then mm.mahall_ward_number end asc nulls last,
          case when v_sort_by = 'ward_asc' then mm.house_num_sort end asc nulls last,
          case when v_sort_by = 'created_at_desc' then mm.created_at end desc nulls last,
          mm.id asc
        limit v_limit offset v_offset
      )
    select
      (select count(distinct mm.house_id)::bigint from matched_members as mm),
      (select count(*)::bigint from matched_members),
      coalesce(
        (
          select pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
              'id', p.id,
              'house_id', p.house_id,
              'full_name', p.full_name,
              'relation', p.relation,
              'gender', p.gender,
              'date_of_birth', p.date_of_birth,
              'age', p.age,
              'effective_age', p.effective_age,
              'marital_status', p.marital_status,
              'unmarried_after_30', p.unmarried_after_30,
              'education', p.education,
              'education_details', p.education_details,
              'education_status', p.education_status,
              'madrasa_education', p.madrasa_education,
              'occupation', p.occupation,
              'occupation_details', p.occupation_details,
              'blood_group', p.blood_group,
              'interested_in_blood_donation', p.interested_in_blood_donation,
              'is_orphan_under_18', p.is_orphan_under_18,
              'wants_competitive_exam_training', p.wants_competitive_exam_training,
              'is_bedridden', p.is_bedridden,
              'has_cancer', p.has_cancer,
              'has_kidney_disease', p.has_kidney_disease,
              'has_disability_over_40_percent', p.has_disability_over_40_percent,
              'has_other_health_condition', p.has_other_health_condition,
              'other_health_condition_details', p.other_health_condition_details,
              'disease', p.disease,
              'remarks', p.remarks,
              'created_at', p.created_at,
              'mahall_house_number', p.mahall_house_number,
              'house_status', p.house_status,
              'house_is_approved', p.house_is_approved,
              'house_name', p.house_name,
              'head_name', p.head_name,
              'mahall_ward_number', p.mahall_ward_number,
              'locality', p.locality,
              'phone_number', p.phone_number,
              'house_type', p.house_type,
              'ration_card_type', p.ration_card_type
            )
          )
          from paged as p
        ),
        '[]'::jsonb
      )
    into v_total_houses, v_total_members, v_items;

    v_total_count := coalesce(v_total_members, 0);
  end if;

  v_has_more := (v_offset + pg_catalog.jsonb_array_length(v_items)) < v_total_count;

  return pg_catalog.jsonb_build_object(
    'view_mode', v_view_mode,
    'total_houses', coalesce(v_total_houses, 0),
    'total_members', coalesce(v_total_members, 0),
    'total_count', coalesce(v_total_count, 0),
    'limit', v_limit,
    'offset', v_offset,
    'has_more', v_has_more,
    'items', v_items
  );
end;
$$;

revoke all on function public.staff_universal_search(uuid, jsonb)
  from public, anon, authenticated;
grant execute on function public.staff_universal_search(uuid, jsonb)
  to service_role;

do $verify$
declare
  v_proc record;
begin
  select p.prosecdef, p.proconfig, p.prosrc
    into v_proc
    from pg_catalog.pg_proc as p
   where p.oid = pg_catalog.to_regprocedure('public.staff_universal_search(uuid, jsonb)');

  if not found or v_proc.prosecdef is distinct from true then
    raise exception 'Migration assertion failed: staff_universal_search must be SECURITY DEFINER';
  end if;

  if v_proc.proconfig is null or not (v_proc.proconfig @> array['search_path=""']::text[]) then
    raise exception 'Migration assertion failed: staff_universal_search must set search_path = ''''';
  end if;

  if has_function_privilege('public', 'public.staff_universal_search(uuid, jsonb)', 'EXECUTE') or
     has_function_privilege('anon', 'public.staff_universal_search(uuid, jsonb)', 'EXECUTE') or
     has_function_privilege('authenticated', 'public.staff_universal_search(uuid, jsonb)', 'EXECUTE') or
     not has_function_privilege('service_role', 'public.staff_universal_search(uuid, jsonb)', 'EXECUTE') then
    raise exception 'Migration assertion failed: staff_universal_search execute privileges must be service_role only';
  end if;

  if v_proc.prosrc ~* '\yh\.pin\y' or v_proc.prosrc ~* '\yauth\.users\y' then
    raise exception 'Migration assertion failed: sensitive field or table reference detected in staff_universal_search';
  end if;

  if v_proc.prosrc ~* '\ypg_catalog\s*\.\s*(greatest|least|position)\s*\(' then
    raise exception 'Migration assertion failed: invalid pg_catalog-qualified SQL keyword detected';
  end if;
end;
$verify$;

commit;
