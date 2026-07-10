import 'package:drive_tuner/src/controllers/controllers.dart';
import 'package:drive_tuner/src/domain/models.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'normal eject preserves authorization for automatic reconnect',
    () async {
      final rememberedDrive = UsbDriveInfo(
        rootUri: 'usb://root',
        name: 'SANDISK',
        totalBytes: 32 << 30,
        freeBytes: 16 << 30,
      );
      final saf = FakeSaf()..drive = rememberedDrive;
      final controller = DriveController(
        saf: saf,
        usb: FakeUsb(),
        system: FakeSystem(),
      );
      await controller.init();

      expect(controller.drive, rememberedDrive);
      await controller.eject();

      expect(controller.drive, isNull);
      expect(saf.releaseDriveCalls, 0);

      await controller.refresh();
      expect(controller.drive, rememberedDrive);
      controller.dispose();
    },
  );

  test('monitor restores a mounted drive when USB event is missed', () async {
    final rememberedDrive = UsbDriveInfo(
      rootUri: 'usb://root',
      name: 'SANDISK',
      totalBytes: 32 << 30,
      freeBytes: 16 << 30,
    );
    final saf = FakeSaf();
    final controller = DriveController(
      saf: saf,
      usb: FakeUsb(),
      system: FakeSystem(),
    );
    await controller.init();
    expect(controller.drive, isNull);

    saf.restoreDrive = rememberedDrive;
    await Future<void>.delayed(const Duration(milliseconds: 2100));

    expect(controller.drive, rememberedDrive);
    controller.dispose();
  });
}
