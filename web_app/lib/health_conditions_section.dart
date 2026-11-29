import 'package:flutter/material.dart';

/// Descriptor for a single structured tri-state health condition row.
class HealthConditionSpec {
  final String key;
  final String label;

  const HealthConditionSpec({required this.key, required this.label});
}

/// Ordered list of structured health conditions stored as nullable booleans on
/// `public.members`.
const List<HealthConditionSpec> healthConditionSpecs = [
  HealthConditionSpec(key: 'is_bedridden', label: 'Bedridden person'),
  HealthConditionSpec(key: 'has_cancer', label: 'Cancer'),
  HealthConditionSpec(key: 'has_kidney_disease', label: 'Kidney disease'),
  HealthConditionSpec(
    key: 'has_serious_illness',
    label: 'Serious illness',
  ),
  HealthConditionSpec(
    key: 'has_disability_over_40_percent',
    label: 'Disability above 40%',
  ),
  HealthConditionSpec(
    key: 'has_other_health_condition',
    label: 'Other health condition',
  ),
];

/// Holds and coordinates tri-state (`true` = Yes, `false` = No,
/// `null` = Not answered) health assessment answers for a member form.
class HealthConditionsController extends ChangeNotifier {
  static const String _otherKey = 'has_other_health_condition';
  static const String _otherDetailsKey = 'other_health_condition_details';

  final Map<String, bool?> _answers;
  final TextEditingController otherDetailsController = TextEditingController();

  /// Preserved read-only legacy free-text `disease` note when editing an older
  /// record; omitted from new save payloads so existing data is never erased.
  final String? legacyDiseaseNote;

  HealthConditionsController({Map<String, dynamic>? existingMember})
    : _answers = {
        for (final spec in healthConditionSpecs)
          spec.key: _parseTriState(existingMember?[spec.key]),
      },
      legacyDiseaseNote = _parseLegacyNote(existingMember?['disease']) {
    if (_answers[_otherKey] == true) {
      otherDetailsController.text =
          existingMember?[_otherDetailsKey]?.toString().trim() ?? '';
    }
  }

  static bool? _parseTriState(dynamic value) {
    if (value is bool) return value;
    return null;
  }

  static String? _parseLegacyNote(dynamic value) {
    if (value == null) return null;
    final trimmed = value.toString().trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  bool? answerFor(String key) => _answers[key];

  bool get isOtherSelected => _answers[_otherKey] == true;

  /// Returns `true` only when every condition is explicitly `false` (No).
  /// Incomplete (`null`) rows never satisfy None of these.
  bool get isNoneSelected => _answers.values.every((value) => value == false);

  /// Updates a single condition cleanly without affecting unrelated conditions.
  /// Tapping an already-selected choice returns that row to `null` (unanswered)
  /// so accidental taps can be undone while keeping Yes/No mutually exclusive.
  void selectConditionChoice(String key, bool choice) {
    if (!_answers.containsKey(key)) return;
    final nextValue = _answers[key] == choice ? null : choice;
    _answers[key] = nextValue;
    if (key == _otherKey && nextValue != true) {
      otherDetailsController.clear();
    }
    notifyListeners();
  }

  /// Toggles "None of these": when unselected, explicitly sets all five
  /// conditions to `false` (No) and clears any stale "Please specify" text.
  /// When already selected, resets all five conditions back to unanswered.
  void toggleNoneOfThese() {
    final nextValue = isNoneSelected ? null : false;
    for (final spec in healthConditionSpecs) {
      _answers[spec.key] = nextValue;
    }
    otherDetailsController.clear();
    notifyListeners();
  }

  /// Serializes the structured health assessment columns for persistence.
  Map<String, dynamic> toPayload() {
    final trimmedDetails = otherDetailsController.text.trim();
    return {
      for (final spec in healthConditionSpecs) spec.key: _answers[spec.key],
      _otherDetailsKey: isOtherSelected && trimmedDetails.isNotEmpty
          ? trimmedDetails
          : null,
    };
  }

  @override
  void dispose() {
    otherDetailsController.dispose();
    super.dispose();
  }
}

/// Responsive, Material 3 card for the structured `Health Conditions & Special Needs`
/// section shared by Household and Committee member forms.
class HealthConditionsSection extends StatelessWidget {
  final HealthConditionsController controller;

  const HealthConditionsSection({super.key, required this.controller});

  static const _green = Color(0xFF2E7D32);
  static const _greenSoft = Color(0xFFE8F5E9);
  static const _greenTintRow = Color(0xFFF6FBF6);
  static const _slateNo = Color(0xFF475569);
  static const _borderColor = Color(0xFFE5E7EB);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return Container(
          margin: const EdgeInsets.only(bottom: 16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            boxShadow: const [
              BoxShadow(
                color: Color(0x0A000000),
                blurRadius: 8,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(
                      Icons.health_and_safety_outlined,
                      size: 18,
                      color: _green,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Health Conditions & Special Needs',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF1F2937),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  'Select Yes or No for each item. Choose None of these if none apply.',
                  style: TextStyle(
                    fontSize: 13,
                    color: Color(0xFF4B5563),
                    height: 1.4,
                  ),
                ),
                if (controller.legacyDiseaseNote != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF9FAFB),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: _borderColor),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Legacy Health Note (Preserved)',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF6B7280),
                            letterSpacing: 0.4,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          controller.legacyDiseaseNote!,
                          style: const TextStyle(
                            fontSize: 13,
                            color: Color(0xFF374151),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                LayoutBuilder(
                  builder: (context, constraints) {
                    if (constraints.maxWidth >= 380) {
                      return _buildDesktopTable();
                    }
                    return _buildMobileCards();
                  },
                ),
                const SizedBox(height: 12),
                _buildNoneOfTheseOption(),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildDesktopTable() {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _borderColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Container(
            color: const Color(0xFFF3F7F3),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: const Row(
              children: [
                Expanded(
                  child: Text(
                    'Health Details',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1F2937),
                    ),
                  ),
                ),
                SizedBox(
                  width: 88,
                  child: Center(
                    child: Text(
                      'Yes',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1F2937),
                      ),
                    ),
                  ),
                ),
                SizedBox(width: 8),
                SizedBox(
                  width: 88,
                  child: Center(
                    child: Text(
                      'No',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF1F2937),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          for (int i = 0; i < healthConditionSpecs.length; i++) ...[
            const Divider(height: 1, thickness: 1, color: _borderColor),
            _buildDesktopRow(healthConditionSpecs[i]),
          ],
          if (controller.isOtherSelected) ...[
            const Divider(height: 1, thickness: 1, color: _borderColor),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: _buildOtherDetailsField(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDesktopRow(HealthConditionSpec spec) {
    final answer = controller.answerFor(spec.key);
    final isYes = answer == true;
    final isNo = answer == false;

    return Container(
      color: isYes ? _greenTintRow : Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Text(
                spec.label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: isYes ? FontWeight.w600 : FontWeight.w500,
                  color: const Color(0xFF111827),
                ),
              ),
            ),
          ),
          SizedBox(
            width: 88,
            child: Center(
              child: TriStateAnswerButton(
                key: ValueKey('health_${spec.key}_yes'),
                semanticsLabel: '${spec.label}: Yes',
                label: 'Yes',
                selected: isYes,
                selectedColor: _green,
                minHeight: 40,
                onTap: () => controller.selectConditionChoice(spec.key, true),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 88,
            child: Center(
              child: TriStateAnswerButton(
                key: ValueKey('health_${spec.key}_no'),
                semanticsLabel: '${spec.label}: No',
                label: 'No',
                selected: isNo,
                selectedColor: _slateNo,
                minHeight: 40,
                onTap: () => controller.selectConditionChoice(spec.key, false),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileCards() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (int i = 0; i < healthConditionSpecs.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          _buildMobileConditionCard(healthConditionSpecs[i]),
          if (healthConditionSpecs[i].key == 'has_other_health_condition' &&
              controller.isOtherSelected) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _greenTintRow,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFA5D6A7)),
              ),
              child: _buildOtherDetailsField(),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildMobileConditionCard(HealthConditionSpec spec) {
    final answer = controller.answerFor(spec.key);
    final isYes = answer == true;
    final isNo = answer == false;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isYes ? _greenTintRow : const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isYes ? const Color(0xFFA5D6A7) : _borderColor,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            spec.label,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: Color(0xFF111827),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TriStateAnswerButton(
                  key: ValueKey('health_${spec.key}_yes'),
                  semanticsLabel: '${spec.label}: Yes',
                  label: 'Yes',
                  selected: isYes,
                  selectedColor: _green,
                  minHeight: 44,
                  onTap: () => controller.selectConditionChoice(spec.key, true),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TriStateAnswerButton(
                  key: ValueKey('health_${spec.key}_no'),
                  semanticsLabel: '${spec.label}: No',
                  label: 'No',
                  selected: isNo,
                  selectedColor: _slateNo,
                  minHeight: 44,
                  onTap: () =>
                      controller.selectConditionChoice(spec.key, false),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildOtherDetailsField() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(bottom: 6),
          child: Row(
            children: [
              Text(
                'Please specify',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF374151),
                ),
              ),
              Text(
                ' *',
                style: TextStyle(
                  color: Color(0xFFD32F2F),
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
        TextFormField(
          key: const ValueKey('health_other_details_field'),
          controller: controller.otherDetailsController,
          maxLines: 2,
          textCapitalization: TextCapitalization.sentences,
          style: const TextStyle(fontSize: 14, color: Color(0xFF111827)),
          decoration: InputDecoration(
            hintText: 'Specify the health condition',
            hintStyle: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 13),
            prefixIcon: const Icon(
              Icons.edit_note_rounded,
              color: _green,
              size: 20,
            ),
            filled: true,
            fillColor: Colors.white,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 12,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: _borderColor),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: _borderColor),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: _green, width: 1.8),
            ),
            errorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: Color(0xFFEF4444)),
            ),
            focusedErrorBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(
                color: Color(0xFFEF4444),
                width: 1.8,
              ),
            ),
          ),
          validator: (value) {
            if (controller.isOtherSelected &&
                (value == null || value.trim().isEmpty)) {
              return 'Please specify the other health condition';
            }
            return null;
          },
        ),
      ],
    );
  }

  Widget _buildNoneOfTheseOption() {
    final isSelected = controller.isNoneSelected;

    return Semantics(
      button: true,
      selected: isSelected,
      label: 'None of these',
      excludeSemantics: true,
      child: Material(
        color: isSelected ? _greenSoft : const Color(0xFFF9FAFB),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: const ValueKey('health_none_of_these'),
          borderRadius: BorderRadius.circular(10),
          onTap: controller.toggleNoneOfThese,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isSelected ? _green : const Color(0xFFD1D5DB),
                width: isSelected ? 1.8 : 1,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  isSelected
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 20,
                  color: isSelected ? _green : const Color(0xFF6B7280),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'None of these',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: isSelected
                          ? FontWeight.w700
                          : FontWeight.w600,
                      color: isSelected
                          ? const Color(0xFF1B5E20)
                          : const Color(0xFF374151),
                    ),
                  ),
                ),
                if (isSelected)
                  const Text(
                    'All marked No',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: _green,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Responsive Yes/No tri-state selector matching [HealthConditionsSection].
class TriStateBooleanField extends StatelessWidget {
  final String fieldKey;
  final String label;
  final bool? value;
  final ValueChanged<bool> onSelectChoice;

  const TriStateBooleanField({
    super.key,
    required this.fieldKey,
    required this.label,
    required this.value,
    required this.onSelectChoice,
  });

  static const _green = Color(0xFF2E7D32);
  static const _greenTintRow = Color(0xFFF6FBF6);
  static const _slateNo = Color(0xFF475569);
  static const _borderColor = Color(0xFFE5E7EB);

  @override
  Widget build(BuildContext context) {
    final isYes = value == true;
    final isNo = value == false;

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 380) {
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: isYes ? _greenTintRow : Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: isYes ? const Color(0xFFA5D6A7) : _borderColor,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: isYes ? FontWeight.w600 : FontWeight.w500,
                        color: const Color(0xFF111827),
                      ),
                    ),
                  ),
                ),
                SizedBox(
                  width: 88,
                  child: Center(
                    child: TriStateAnswerButton(
                      key: ValueKey('${fieldKey}_yes'),
                      semanticsLabel: '$label: Yes',
                      label: 'Yes',
                      selected: isYes,
                      selectedColor: _green,
                      minHeight: 40,
                      onTap: () => onSelectChoice(true),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 88,
                  child: Center(
                    child: TriStateAnswerButton(
                      key: ValueKey('${fieldKey}_no'),
                      semanticsLabel: '$label: No',
                      label: 'No',
                      selected: isNo,
                      selectedColor: _slateNo,
                      minHeight: 40,
                      onTap: () => onSelectChoice(false),
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: isYes ? _greenTintRow : const Color(0xFFF9FAFB),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isYes ? const Color(0xFFA5D6A7) : _borderColor,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF111827),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TriStateAnswerButton(
                      key: ValueKey('${fieldKey}_yes'),
                      semanticsLabel: '$label: Yes',
                      label: 'Yes',
                      selected: isYes,
                      selectedColor: _green,
                      minHeight: 44,
                      onTap: () => onSelectChoice(true),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TriStateAnswerButton(
                      key: ValueKey('${fieldKey}_no'),
                      semanticsLabel: '$label: No',
                      label: 'No',
                      selected: isNo,
                      selectedColor: _slateNo,
                      minHeight: 44,
                      onTap: () => onSelectChoice(false),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class TriStateAnswerButton extends StatelessWidget {
  final String semanticsLabel;
  final String label;
  final bool selected;
  final Color selectedColor;
  final double minHeight;
  final VoidCallback onTap;

  const TriStateAnswerButton({
    super.key,
    required this.semanticsLabel,
    required this.label,
    required this.selected,
    required this.selectedColor,
    required this.minHeight,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: semanticsLabel,
      excludeSemantics: true,
      child: Material(
        color: selected ? selectedColor : Colors.white,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            constraints: BoxConstraints(minHeight: minHeight, minWidth: 74),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: selected ? selectedColor : const Color(0xFFD1D5DB),
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected) ...[
                  const Icon(
                    Icons.check_rounded,
                    size: 15,
                    color: Colors.white,
                  ),
                  const SizedBox(width: 4),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? Colors.white : const Color(0xFF4B5563),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
