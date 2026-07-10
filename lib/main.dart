import 'package:flutter/material.dart';

import 'src/app.dart';
import 'src/controllers/controllers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final services = await AppServices.production();
  runApp(DriveTunerApp(services: services));
}
