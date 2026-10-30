import 'package:flutter/services.dart';

/// How the draft field wants the system IME to behave, mirroring Haven's
/// `HavenKeyboardMode`. The draft is sent to the PC as text, so the default
/// is Standard: Chinese composition and voice typing must keep working.
enum ImeMode { secure, standard, raw, custom }

/// Individual EditorInfo-style toggles for [ImeMode.custom]. Flutter only
/// exposes a subset directly; the rest are kept here as the single place
/// future native bridge work would read from.
class ImeFlagSet {
  final bool noSuggestions;
  final bool visiblePassword;
  final bool autoCorrect;
  final bool noPersonalizedLearning;
  final bool noExtractUi;

  const ImeFlagSet({
    this.noSuggestions = false,
    this.visiblePassword = false,
    this.autoCorrect = true,
    this.noPersonalizedLearning = false,
    this.noExtractUi = true,
  });
}

class ImePolicy {
  final ImeMode mode;
  final ImeFlagSet customFlags;

  const ImePolicy.secure()
      : mode = ImeMode.secure,
        customFlags = const ImeFlagSet(
          noSuggestions: true,
          visiblePassword: true,
          autoCorrect: false,
          noPersonalizedLearning: true,
        );

  const ImePolicy.standard()
      : mode = ImeMode.standard,
        customFlags = const ImeFlagSet();

  const ImePolicy.raw()
      : mode = ImeMode.raw,
        customFlags = const ImeFlagSet(
          noSuggestions: true,
          autoCorrect: false,
          noPersonalizedLearning: true,
        );

  const ImePolicy.custom([this.customFlags = const ImeFlagSet()])
      : mode = ImeMode.custom;

  ImeFlagSet get _effective {
    switch (mode) {
      case ImeMode.secure:
        return const ImeFlagSet(
          noSuggestions: true,
          visiblePassword: true,
          autoCorrect: false,
          noPersonalizedLearning: true,
        );
      case ImeMode.standard:
        return const ImeFlagSet();
      case ImeMode.raw:
        return const ImeFlagSet(
          noSuggestions: true,
          autoCorrect: false,
          noPersonalizedLearning: true,
        );
      case ImeMode.custom:
        return customFlags;
    }
  }

  TextInputType get keyboardType => _effective.visiblePassword
      ? TextInputType.visiblePassword
      : TextInputType.multiline;

  bool get autocorrect => _effective.autoCorrect;

  bool get enableSuggestions => !_effective.noSuggestions;
}
