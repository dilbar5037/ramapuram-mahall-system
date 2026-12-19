# Ramapuram Mahall System

A community household and member management platform built with Flutter Web and Supabase. It tracks mahall numbers (unique house IDs), mobile numbers, head of family, household members, occupations, diseases, birth/death records, and notes.

## Architecture & Modules

- **Resident Portal** — One account per household with autosaved member forms and live completion progress.
- **Committee Workspace** — Household record review, member and Household Head management, resident password reset codes, and CSV backup export.
- **Admin Portal** — Committee account lifecycle management, staff password reset requests, and role-ceiling enforcement.

## Tech Stack

- **Frontend:** Flutter Web (Dart SDK `^3.13.0`)
- **Backend:** Supabase (PostgreSQL, Row-Level Security, atomic RPCs, Deno Edge Functions)

## Security Highlights

- **RLS Isolation** — Row-Level Security policies scope household and member records strictly by account role and ownership.
- **Atomic Household Head Transfers** — Dedicated RPCs execute head-of-family changes atomically to prevent inconsistent states.
- **Role-Ceiling Enforcement** — Staff and committee actions enforce strict privilege ceilings server-side.
- **Hashed 6-Digit Recovery Codes** — Resident password recovery uses hashed/encrypted 6-digit codes instead of plaintext secrets.

## Quick Local Setup

1. Clone the repository:
   ```bash
   git clone <repository-url>
   cd ramapuram-mahall-system
   ```

2. Configure environment variables:
   ```bash
   cp web_app/.env.example web_app/.env
   ```
   Fill in `SUPABASE_URL` and `SUPABASE_ANON_KEY` in `web_app/.env` for your local or development Supabase instance.

3. Start Supabase locally (requires Supabase CLI and Docker):
   ```bash
   supabase start
   ```

4. Install Flutter dependencies and run the web app:
   ```bash
   cd web_app
   flutter pub get
   flutter run -d chrome
   ```

## Testing

### Flutter

```bash
cd web_app
flutter analyze --no-fatal-infos
flutter test --reporter compact
```

### Supabase Edge Functions (Deno)

```bash
deno test --allow-read supabase/functions/manage-committee-members/head_transfer.test.ts
deno test --allow-read supabase/functions/register-household/handler.test.ts
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for guidelines on reporting issues, submitting pull requests, and handling sensitive data.

## License

This project is licensed under the [MIT License](LICENSE).
