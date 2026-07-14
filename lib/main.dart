import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'src/app.dart';
import 'src/controllers/controllers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    final license = await rootBundle.loadString('assets/licenses/LGPL-2.1.txt');
    yield LicenseEntryWithLineBreaks(const <String>['Jump3r / LAME'], license);
  });
  final services = await AppServices.production();
  runApp(DriveTunerApp(services: services));
}
