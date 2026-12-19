import 'dart:io';
import 'package:anx_reader/service/tts/qwen_session.dart';
import 'package:anx_reader/service/tts/qwen_tts_backend.dart';
import 'package:flutter/material.dart';

class QwenTtsForm extends StatefulWidget {
  const QwenTtsForm({super.key, this.onModelChanged});
  final VoidCallback? onModelChanged;
  @override
  State<QwenTtsForm> createState() => _QwenTtsFormState();
}

class _QwenTtsFormState extends State<QwenTtsForm> {
  final provider = QwenTtsProvider.instance;
  late final config = provider.getConfig();
  final secret = TextEditingController();
  bool busy = false;
  String status = '';

  @override
  void dispose() {
    secret.dispose();
    super.dispose();
  }

  void change(String key, String value) {
    config[key] = value;
    provider.saveConfig(config);
    if (key == 'model') {
      setState(() {});
      widget.onModelChanged?.call();
    } else if (key != 'instruction') {
      secret.clear();
      setState(() => status = '');
      if (key == 'region') widget.onModelChanged?.call();
    }
  }

  Future<void> apply({bool save = false, bool remove = false}) async {
    setState(() => busy = true);
    try {
      if (remove) {
        await provider.forgetKey();
      } else {
        await provider.setKey(secret.text, remember: save);
      }
      if (!mounted) return;
      secret.clear();
      status = remove
          ? '已清除此业务空间的密钥'
          : save
              ? '已保存到 macOS 钥匙串，可在下方选择音色试听'
              : '本次运行有效，可在下方选择音色试听';
    } on QwenFailure catch (e) {
      status = e.message;
    } catch (_) {
      status = '钥匙串操作失败，请检查系统授权，或选择仅本次使用';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      DropdownButtonFormField<String>(
        initialValue: config['model'],
        isExpanded: true,
        decoration: const InputDecoration(
            labelText: '语音合成模型', border: OutlineInputBorder()),
        items: [
          for (final m in BailianModel.values)
            DropdownMenuItem(value: m.id, child: Text(m.label))
        ],
        onChanged: busy
            ? null
            : (v) {
                if (v != null && v != config['model']) change('model', v);
              },
      ),
      const SizedBox(height: 6),
      const Text('试听和朗读会把文本发送到阿里云百炼，可能产生费用。请使用同一地域的业务空间 ID 和 API Key。'),
      const SizedBox(height: 16),
      DropdownButtonFormField<String>(
        initialValue: config['region'],
        decoration: const InputDecoration(
            labelText: '地域', border: OutlineInputBorder()),
        items: const [
          DropdownMenuItem(value: 'cn-beijing', child: Text('北京')),
          DropdownMenuItem(value: 'ap-southeast-1', child: Text('新加坡')),
        ],
        onChanged: busy
            ? null
            : (v) {
                if (v != null) change('region', v);
              },
      ),
      if (config['model'] == BailianModel.flash.id &&
          config['region'] != 'cn-beijing')
        const Text('龙小诚、龙三叔等音色仅在北京地域提供，需使用北京的业务空间和密钥。'),
      const SizedBox(height: 16),
      TextFormField(
          initialValue: config['workspace'],
          enabled: !busy,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(
              labelText: '业务空间 ID / Workspace ID',
              helperText: '百炼控制台 → 选择地域 → 右上角业务空间 → 复制业务空间 ID',
              helperMaxLines: 3,
              border: OutlineInputBorder()),
          onChanged: (v) => change('workspace', v)),
      const SizedBox(height: 16),
      TextField(
          controller: secret,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          enabled: !busy,
          decoration: InputDecoration(
              labelText: '百炼 API Key',
              border: const OutlineInputBorder(),
              helperText: Platform.isMacOS ? '已保存的密钥在播放时从钥匙串读取，此处不回显。' : null,
              helperMaxLines: 2)),
      Wrap(spacing: 8, children: [
        TextButton(
            onPressed: busy ? null : () => apply(), child: const Text('仅本次使用')),
        if (Platform.isMacOS)
          TextButton(
              onPressed: busy ? null : () => apply(save: true),
              child: const Text('保存到钥匙串')),
        TextButton(
            onPressed: busy ? null : () => apply(remove: true),
            child: const Text('清除密钥')),
      ]),
      if (status.isNotEmpty) Text(status),
      const SizedBox(height: 12),
      if (BailianModel.fromId(config['model']).isQwen)
        TextFormField(
            initialValue: config['instruction'],
            enabled: !busy,
            decoration: const InputDecoration(
                labelText: '朗读风格（可选）',
                hintText: '语气自然沉稳，停顿清晰',
                border: OutlineInputBorder()),
            onChanged: (v) => change('instruction', v)),
    ]);
  }
}
