import 'package:flauncher/lite_tv/tv_focus.dart';
import 'package:flutter/material.dart';

import '../tv_text_field.dart';
import 'package:flutter/services.dart';

import 'library.dart';

class ParentalDialog extends StatefulWidget {
  const ParentalDialog({super.key, required this.library, required this.english});
  final IptvLibrary library;
  final bool english;

  @override
  State<ParentalDialog> createState() => _ParentalDialogState();
}

class _ParentalDialogState extends State<ParentalDialog> {
  final _pin = TextEditingController();
  late final _groups = widget.library.parental.groups;
  String? _message;
  String t(String ru, String en) => widget.english ? en : ru;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  void _unlock() {
    if (widget.library.parental.unlock(_pin.text)) {
      _pin.clear();
      widget.library.policyChanged();
      setState(() => _message = null);
    } else {
      setState(
        () => _message = t(
          'PIN не принят. После пяти попыток подождите минуту.',
          'PIN rejected. Wait a minute after five attempts.',
        ),
      );
    }
  }

  Future<void> _save() async {
    if (await widget.library.parental.save(_pin.text, _groups)) {
      _pin.clear();
      widget.library.policyChanged();
      if (mounted) Navigator.of(context).pop();
    } else if (mounted) {
      setState(
        () => _message = t('Выберите группы и задайте PIN из 4–8 цифр.', 'Select groups and provide a 4–8 digit PIN.'),
      );
    }
  }

  Future<void> _disable() async {
    await widget.library.parental.disable();
    widget.library.policyChanged();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final policy = widget.library.parental;
    final available = {...widget.library.groups, ...policy.groups}.toList()..sort();
    return AlertDialog(
      title: Text(t('Родительский контроль IPTV', 'IPTV parental controls')),
      content: SizedBox(
        width: 455,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!policy.canManage)
                Text(
                  t(
                    'Введите PIN, чтобы открыть защищённые группы и управление источниками в текущем сеансе.',
                    'Enter your PIN to unlock protected groups and source editing for this session.',
                  ),
                ),
              TvTextField(
                controller: _pin,
                obscureText: true,
                maxLength: 8,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                  labelText: policy.enabled && policy.canManage
                      ? t('Новый PIN (необязательно)', 'New PIN (optional)')
                      : 'PIN',
                ),
                onSubmitted: policy.canManage ? null : (_) => _unlock(),
              ),
              if (policy.canManage)
                for (final group in available)
                  TvFocusRegion(
                    child: CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _groups.contains(group),
                      title: Text(group.isEmpty ? t('Без категории', 'Uncategorized') : group),
                      onChanged: (value) => setState(() {
                        if (value == true) {
                          _groups.add(group);
                        } else {
                          _groups.remove(group);
                        }
                      }),
                    ),
                  ),
              if (_message case final message?) Text(message),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(t('Закрыть', 'Close'))),
        if (!policy.canManage) FilledButton(onPressed: _unlock, child: Text(t('Разблокировать', 'Unlock'))),
        if (policy.canManage && policy.enabled) ...[
          TextButton(onPressed: _disable, child: Text(t('Отключить PIN', 'Disable PIN'))),
          OutlinedButton(
            onPressed: () {
              policy.lock();
              _pin.clear();
              widget.library.policyChanged();
              setState(() => _message = null);
            },
            child: Text(t('Заблокировать', 'Lock')),
          ),
        ],
        if (policy.canManage)
          FilledButton(onPressed: available.isEmpty ? null : _save, child: Text(t('Сохранить', 'Save'))),
      ],
    );
  }
}
