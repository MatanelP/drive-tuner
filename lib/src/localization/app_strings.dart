import 'package:flutter/widgets.dart';

String appNameFor(Locale locale) => switch (locale.languageCode) {
  'he' => 'DriveTuner',
  _ => 'DriveTuner',
};
