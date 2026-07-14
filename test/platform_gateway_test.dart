import 'package:drive_tuner/src/platform/gateways.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methods = MethodChannel('drivetuner/methods');

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, null);
  });

  test('image picker maps one selected document', () async {
    MethodCall? received;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (call) async {
          received = call;
          return <String, Object?>{
            'uri': 'content://images/cover',
            'name': 'cover.png',
            'size': 12345,
          };
        });

    final picked = await ChannelGateways().pickImageFile();

    expect(received?.method, 'pickImageFile');
    expect(picked?.uri, 'content://images/cover');
    expect(picked?.name, 'cover.png');
    expect(picked?.sizeBytes, 12345);
  });

  test('cancelling image picker returns null', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (_) async => null);

    expect(await ChannelGateways().pickImageFile(), isNull);
  });

  test('player forwards bounded range and loop updates', () async {
    final received = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (call) async {
          received.add(call);
          return null;
        });
    final gateway = ChannelGateways();

    await gateway.play(
      '/tmp/preview.mp3',
      startMs: 1200,
      endMs: 3400,
      loop: true,
    );
    await gateway.setLoop(false);

    expect(received[0].method, 'playerPlay');
    expect(received[0].arguments, {
      'path': '/tmp/preview.mp3',
      'startMs': 1200,
      'endMs': 3400,
      'loop': true,
    });
    expect(received[1].method, 'playerSetLoop');
    expect(received[1].arguments, {'loop': false});
  });

  test('player forwards full neutral project clip sequence', () async {
    MethodCall? received;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(methods, (call) async {
          received = call;
          return null;
        });

    await ChannelGateways().playClipSequence(
      sourcePath: '/tmp/source.mp3',
      playbackId: 'editor://track/revision-7',
      clips: const [
        PlayerClipRange(sourceStartMs: 1000, sourceEndMs: 4000),
        PlayerClipRange(sourceStartMs: 8000, sourceEndMs: 10000),
      ],
      startMs: 1500,
      endMs: 4500,
      loop: true,
    );

    expect(received?.method, 'playerPlayClipSequence');
    expect(received?.arguments, {
      'path': '/tmp/source.mp3',
      'playbackId': 'editor://track/revision-7',
      'clips': [
        {'sourceStartMs': 1000, 'sourceEndMs': 4000},
        {'sourceStartMs': 8000, 'sourceEndMs': 10000},
      ],
      'startMs': 1500,
      'endMs': 4500,
      'loop': true,
    });
  });
}
