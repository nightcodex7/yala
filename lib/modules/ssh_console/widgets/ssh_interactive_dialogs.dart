// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'dart:async';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';

/// Strips control sequences from server-supplied SSH challenge text before UI display.
String _sanitizeChallengeText(String raw) {
  return raw
      .replaceAll(RegExp(r'\x1B\[[0-9;:<=>?]*[@-~]'), '')
      .replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]'), '')
      .trim();
}

/// Presents a single bounded foreground dialog for an encrypted SSH private key
/// passphrase when the user chose not to remember the passphrase on disk.
///
/// Returns `null` if cancelled, timed out, or the caller scope became invalid.
Future<String?> showSshPassphrasePromptDialog(
  BuildContext context, {
  required String keySummary,
  required bool Function() isStillValid,
  Duration responseTimeout = const Duration(seconds: 90),
  Listenable? cancelTrigger,
}) async {
  if (!context.mounted || !isStillValid()) return null;

  final result = await showDialog<String?>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _SshPassphraseDialog(
      keySummary: keySummary,
      isStillValid: isStillValid,
      responseTimeout: responseTimeout,
      cancelTrigger: cancelTrigger,
    ),
  );
  return isStillValid() ? result : null;
}

class _SshPassphraseDialog extends StatefulWidget {
  final String keySummary;
  final bool Function() isStillValid;
  final Duration responseTimeout;
  final Listenable? cancelTrigger;

  const _SshPassphraseDialog({
    required this.keySummary,
    required this.isStillValid,
    required this.responseTimeout,
    this.cancelTrigger,
  });

  @override
  State<_SshPassphraseDialog> createState() => _SshPassphraseDialogState();
}

class _SshPassphraseDialogState extends State<_SshPassphraseDialog> {
  final TextEditingController _controller = TextEditingController();
  Timer? _timeoutTimer;
  bool _obscure = true;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    widget.cancelTrigger?.addListener(_onCancel);
    _timeoutTimer = Timer(widget.responseTimeout, () => _close(null));
    if (!widget.isStillValid()) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _close(null));
    }
  }

  void _onCancel() => _close(null);

  void _close(String? result) {
    if (_closed) return;
    _closed = true;
    _timeoutTimer?.cancel();
    if (mounted) {
      Navigator.of(context).pop(result);
    }
  }

  @override
  void dispose() {
    widget.cancelTrigger?.removeListener(_onCancel);
    _timeoutTimer?.cancel();
    _controller.clear();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      icon: const Icon(Icons.key_rounded),
      title: Text(l10n?.sshPassphrasePromptTitle ?? 'Enter Key Passphrase'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n?.sshPassphrasePromptBody(widget.keySummary) ??
                'Unlock private key (${widget.keySummary}) for this connection attempt. It will not be saved.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            obscureText: _obscure,
            enableSuggestions: false,
            autocorrect: false,
            onSubmitted: (val) {
              if (!widget.isStillValid()) {
                _close(null);
                return;
              }
              if (val.isNotEmpty) {
                _close(val);
              }
            },
            decoration: InputDecoration(
              labelText: l10n?.sshKeyPassphraseLabel ?? 'Passphrase',
              border: const OutlineInputBorder(),
              isDense: true,
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure
                      ? Icons.visibility_off_rounded
                      : Icons.visibility_rounded,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => _close(null),
          child: Text(l10n?.actionCancel ?? 'Cancel'),
        ),
        FilledButton(
          onPressed: () {
            if (!widget.isStillValid()) {
              _close(null);
              return;
            }
            final val = _controller.text;
            _close(val.isEmpty ? null : val);
          },
          child: Text(l10n?.sshUnlockKeyAction ?? 'Unlock'),
        ),
      ],
    );
  }
}

/// Presents a single bounded foreground challenge dialog for SSH
/// `keyboard-interactive` authentication (RFC 4256), supporting empty
/// informational rounds, multi-prompt rounds, and per-prompt echo hiding.
///
/// Returns `null` if cancelled, timed out, or [isStillValid] becomes false.
Future<List<String>?> showSshKeyboardInteractiveDialog(
  BuildContext context, {
  required SSHUserInfoRequest request,
  required bool Function() isStillValid,
  Duration responseTimeout = const Duration(seconds: 90),
  Listenable? cancelTrigger,
}) async {
  if (!context.mounted || !isStillValid()) return null;

  final result = await showDialog<List<String>?>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _SshKeyboardInteractiveDialog(
      request: request,
      isStillValid: isStillValid,
      responseTimeout: responseTimeout,
      cancelTrigger: cancelTrigger,
    ),
  );
  if (!isStillValid() || result == null) return null;
  if (result.length != request.prompts.length) return null;
  return result;
}

class _SshKeyboardInteractiveDialog extends StatefulWidget {
  final SSHUserInfoRequest request;
  final bool Function() isStillValid;
  final Duration responseTimeout;
  final Listenable? cancelTrigger;

  const _SshKeyboardInteractiveDialog({
    required this.request,
    required this.isStillValid,
    required this.responseTimeout,
    this.cancelTrigger,
  });

  @override
  State<_SshKeyboardInteractiveDialog> createState() =>
      _SshKeyboardInteractiveDialogState();
}

class _SshKeyboardInteractiveDialogState
    extends State<_SshKeyboardInteractiveDialog> {
  late final List<TextEditingController> _controllers;
  Timer? _timeoutTimer;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    _controllers = List<TextEditingController>.generate(
      widget.request.prompts.length,
      (_) => TextEditingController(),
    );
    widget.cancelTrigger?.addListener(_onCancel);
    _timeoutTimer = Timer(widget.responseTimeout, () => _close(null));
    if (!widget.isStillValid()) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _close(null));
    }
  }

  void _onCancel() => _close(null);

  void _close(List<String>? result) {
    if (_closed) return;
    _closed = true;
    _timeoutTimer?.cancel();
    if (mounted) {
      Navigator.of(context).pop(result);
    }
  }

  @override
  void dispose() {
    widget.cancelTrigger?.removeListener(_onCancel);
    _timeoutTimer?.cancel();
    for (final c in _controllers) {
      c.clear();
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final titleText = _sanitizeChallengeText(widget.request.name);
    final instructionText = _sanitizeChallengeText(widget.request.instruction);
    final prompts = widget.request.prompts;

    return AlertDialog(
      icon: const Icon(Icons.verified_user_outlined),
      title: Text(
        titleText.isNotEmpty
            ? titleText
            : (l10n?.sshKbdInteractiveTitle ?? 'SSH Verification'),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (instructionText.isNotEmpty) ...[
              Text(
                instructionText,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (prompts.isNotEmpty) const SizedBox(height: 12),
            ],
            if (prompts.isEmpty && instructionText.isEmpty)
              Text(
                l10n?.sshKbdInteractiveContinuePrompt ??
                    'Server requested interactive confirmation to continue.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            for (var i = 0; i < prompts.length; i++) ...[
              if (i > 0) const SizedBox(height: 10),
              TextField(
                controller: _controllers[i],
                autofocus: i == 0,
                obscureText: !prompts[i].echo,
                enableSuggestions: prompts[i].echo,
                autocorrect: false,
                textInputAction: i == prompts.length - 1
                    ? TextInputAction.done
                    : TextInputAction.next,
                onSubmitted: i == prompts.length - 1
                    ? (_) {
                        if (!widget.isStillValid()) {
                          _close(null);
                          return;
                        }
                        _close([for (final c in _controllers) c.text]);
                      }
                    : null,
                decoration: InputDecoration(
                  labelText:
                      _sanitizeChallengeText(prompts[i].promptText).isNotEmpty
                      ? _sanitizeChallengeText(prompts[i].promptText)
                      : (l10n?.sshKbdInteractivePromptLabel(i + 1) ??
                            'Response ${i + 1}'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => _close(null),
          child: Text(l10n?.actionCancel ?? 'Cancel'),
        ),
        FilledButton(
          onPressed: () {
            if (!widget.isStillValid()) {
              _close(null);
              return;
            }
            _close([for (final c in _controllers) c.text]);
          },
          child: Text(
            prompts.isEmpty
                ? (l10n?.sshActionContinue ?? 'Continue')
                : (l10n?.sshSubmitChallengeAction ?? 'Submit'),
          ),
        ),
      ],
    );
  }
}
