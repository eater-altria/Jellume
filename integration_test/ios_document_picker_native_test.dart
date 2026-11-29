import 'dart:async';
import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

// Interactive native regression: use a dedicated iOS simulator and cancel both
// system Files panels through Computer Use. No credentials or settings are read.
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  binding.shouldPropagateDevicePointerEvents = true;
  testWidgets(
    'document-only iOS picker imports and exports without media SDKs',
    (tester) async {
      expect(defaultTargetPlatform, TargetPlatform.iOS);
      final semantics = tester.ensureSemantics();
      try {
        final completed = Completer<void>();
        await tester.pumpWidget(_DocumentPickerProbe(completed: completed));
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => completed.future.timeout(const Duration(minutes: 8)),
        );
        await tester.pump();
        expect(find.text('文档导入与截图保存取消流程通过'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );
}

class _DocumentPickerProbe extends StatefulWidget {
  const _DocumentPickerProbe({required this.completed});
  final Completer<void> completed;
  @override
  State<_DocumentPickerProbe> createState() => _DocumentPickerProbeState();
}

class _DocumentPickerProbeState extends State<_DocumentPickerProbe> {
  int step = 0;
  bool busy = false;
  String status = '依次打开两个系统文件面板，均点击取消。不要选择个人文件。';

  Future<void> checkPicker() async {
    if (busy || step >= 2) return;
    setState(() {
      busy = true;
      status = '请在系统文件面板点击取消';
    });
    try {
      if (step == 0) {
        debugPrint('DOCUMENT_PICKER_PROBE: import-open');
        final result = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: ['srt', 'ass', 'ssa', 'vtt', 'xml', 'json'],
          withData: true,
        );
        if (result != null) throw StateError('This test requires cancellation');
      } else {
        debugPrint('DOCUMENT_PICKER_PROBE: export-open');
        final result = await FilePicker.platform.saveFile(
          dialogTitle: '保存合成截图',
          fileName: 'jellume-native-document-test.png',
          bytes: base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jf9sAAAAASUVORK5CYII=',
          ),
        );
        if (result != null) throw StateError('This test requires cancellation');
      }
      if (!mounted) return;
      setState(() {
        step++;
        busy = false;
        status = step == 1 ? '导入取消通过，请继续验证截图保存' : '文档导入与截图保存取消流程通过';
      });
      debugPrint('DOCUMENT_PICKER_PROBE: step-$step-passed');
      if (step == 2) widget.completed.complete();
    } catch (error, stack) {
      if (mounted) {
        setState(() {
          busy = false;
          status = '验收失败：$error';
        });
      }
      if (!widget.completed.isCompleted) {
        widget.completed.completeError(error, stack);
      }
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      appBar: AppBar(title: const Text('iOS 文档选择器原生验收')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(status),
              const SizedBox(height: 24),
              FilledButton(
                onPressed: busy || step >= 2 ? null : checkPicker,
                child: Text(step == 0 ? '验证字幕与弹幕文档导入' : '验证视频截图保存'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
