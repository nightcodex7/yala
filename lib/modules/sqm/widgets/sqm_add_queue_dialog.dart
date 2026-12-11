// Copyright (C) 2026 @nightcodex7
// SPDX-License-Identifier: GPL-3.0-or-later

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:yet_another_luci_app/design/luci_design_system.dart';
import 'package:yet_another_luci_app/l10n/app_localizations.dart';
import '../models/sqm_overview.dart';
import '../models/sqm_preset.dart';
import '../models/sqm_queue.dart';

/// Shows an upfront configuration dialog to create a new SQM queue instance.
///
/// Collects UCI section name, target interface, connection preset, Download/Upload
/// shaping speeds (Mbps), and initial enablement before writing `/etc/config/sqm`
/// so users do not accidentally commit an active `0 / 0 Mbps` unshaped queue.
Future<SqmQueue?> showSqmAddQueueDialog(
  BuildContext context, {
  required String suggestedName,
  required String initialInterface,
  required SqmOverview overview,
  required Set<String> existingQueueNames,
  required Set<String> reservedInterfaceNames,
}) {
  return showDialog<SqmQueue>(
    context: context,
    builder: (ctx) => _SqmAddQueueDialog(
      suggestedName: suggestedName,
      initialInterface: initialInterface,
      overview: overview,
      existingQueueNames: existingQueueNames,
      reservedInterfaceNames: reservedInterfaceNames,
    ),
  );
}

class _SqmAddQueueDialog extends StatefulWidget {
  final String suggestedName;
  final String initialInterface;
  final SqmOverview overview;
  final Set<String> existingQueueNames;
  final Set<String> reservedInterfaceNames;

  const _SqmAddQueueDialog({
    required this.suggestedName,
    required this.initialInterface,
    required this.overview,
    required this.existingQueueNames,
    required this.reservedInterfaceNames,
  });

  @override
  State<_SqmAddQueueDialog> createState() => _SqmAddQueueDialogState();
}

class _SqmAddQueueDialogState extends State<_SqmAddQueueDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _downloadController;
  late final TextEditingController _uploadController;
  late String _selectedInterface;
  late SqmPreset _selectedPreset;
  bool _enabled = true;
  bool _showZeroBandwidthError = false;

  static final RegExp _uciNameRegex = RegExp(r'^[a-zA-Z0-9_]+$');

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.suggestedName);
    _downloadController = TextEditingController();
    _uploadController = TextEditingController();
    _selectedInterface = widget.initialInterface;
    _selectedPreset = widget.initialInterface.toLowerCase().startsWith('pppoe')
        ? SqmPreset.vdslPppoe
        : SqmPreset.cakeFiber;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _downloadController.dispose();
    _uploadController.dispose();
    super.dispose();
  }

  double get _downloadMbps =>
      double.tryParse(_downloadController.text.trim()) ?? 0.0;

  double get _uploadMbps =>
      double.tryParse(_uploadController.text.trim()) ?? 0.0;

  bool get _hasConfiguredBandwidth => _downloadMbps > 0 || _uploadMbps > 0;

  void _submit() {
    final formValid = _formKey.currentState?.validate() ?? false;
    if (!formValid) return;

    if (_enabled && !_hasConfiguredBandwidth) {
      setState(() => _showZeroBandwidthError = true);
      return;
    }

    final cleanName = _nameController.text.trim();
    final queue = SqmQueue(
      name: cleanName,
      enabled: _enabled,
      interface: _selectedInterface,
      download: (_downloadMbps * 1000).round(),
      upload: (_uploadMbps * 1000).round(),
      qdisc: _selectedPreset.qdisc,
      script: _selectedPreset.script,
      linklayer: _selectedPreset.linklayer,
      overhead: _selectedPreset.overhead,
      qdiscAdvanced: _selectedPreset.qdiscAdvanced,
    );

    Navigator.of(context).pop(queue);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    final interfaces = {
      ...widget.overview.networkInterfaces,
      if (_selectedInterface.isNotEmpty) _selectedInterface,
    }.where((i) => i.isNotEmpty).toList()..sort();

    return AlertDialog(
      actionsOverflowButtonSpacing: 8,
      actionsOverflowDirection: VerticalDirection.down,
      title: Row(
        children: [
          Icon(
            Icons.add_circle_outline_rounded,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'Add SQM Queue',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 440,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  controller: _nameController,
                  decoration: InputDecoration(
                    labelText: 'Queue Name (UCI ID)',
                    hintText: 'e.g. sqm1',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    isDense: true,
                  ),
                  validator: (val) {
                    final trimmed = val?.trim() ?? '';
                    if (trimmed.isEmpty) {
                      return 'Queue name is required';
                    }
                    if (!_uciNameRegex.hasMatch(trimmed)) {
                      return 'Use letters, numbers, or underscores only';
                    }
                    final lower = trimmed.toLowerCase();
                    if (widget.existingQueueNames.contains(lower)) {
                      return 'A queue named "$trimmed" already exists';
                    }
                    if (widget.reservedInterfaceNames.contains(lower)) {
                      return 'Cannot match network interface name "$trimmed"';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: LuciSpacing.md),
                DropdownButtonFormField<String>(
                  initialValue: interfaces.contains(_selectedInterface)
                      ? _selectedInterface
                      : (interfaces.isNotEmpty ? interfaces.first : null),
                  isExpanded: true,
                  borderRadius: BorderRadius.circular(16),
                  dropdownColor: theme.colorScheme.surfaceContainerHigh,
                  menuMaxHeight: 360,
                  decoration: InputDecoration(
                    labelText: l10n?.modSqmInterfaceLabel ?? 'Interface',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    isDense: true,
                  ),
                  items: interfaces
                      .map(
                        (iface) => DropdownMenuItem(
                          value: iface,
                          child: Text(
                            widget.overview.interfaceLabel(iface),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (val) {
                    if (val == null) return;
                    setState(() {
                      _selectedInterface = val;
                      if (val.toLowerCase().startsWith('pppoe')) {
                        _selectedPreset = SqmPreset.vdslPppoe;
                      }
                    });
                  },
                ),
                const SizedBox(height: LuciSpacing.md),
                DropdownButtonFormField<SqmPreset>(
                  initialValue: _selectedPreset,
                  isExpanded: true,
                  borderRadius: BorderRadius.circular(16),
                  dropdownColor: theme.colorScheme.surfaceContainerHigh,
                  menuMaxHeight: 360,
                  decoration: InputDecoration(
                    labelText: 'Connection Profile Preset',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    isDense: true,
                  ),
                  items: SqmPreset.presets
                      .map(
                        (preset) => DropdownMenuItem(
                          value: preset,
                          child: Text(
                            '${preset.title} (${preset.qdisc.toUpperCase()})',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (preset) {
                    if (preset != null) {
                      setState(() => _selectedPreset = preset);
                    }
                  },
                ),
                const SizedBox(height: 6),
                Text(
                  '${_selectedPreset.qdisc.toUpperCase()} • ${_selectedPreset.script} • Overhead ${_selectedPreset.overhead}B',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: LuciSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _downloadController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                            RegExp(r'^\d*\.?\d*'),
                          ),
                        ],
                        decoration: InputDecoration(
                          labelText:
                              l10n?.modSqmDownloadLabel ?? 'Download (Mbps)',
                          hintText: 'e.g. 100',
                          suffixText: 'Mbps',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          isDense: true,
                        ),
                        onChanged: (_) {
                          if (_showZeroBandwidthError &&
                              _hasConfiguredBandwidth) {
                            setState(() => _showZeroBandwidthError = false);
                          } else {
                            setState(() {});
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: LuciSpacing.sm),
                    Expanded(
                      child: TextFormField(
                        controller: _uploadController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                            RegExp(r'^\d*\.?\d*'),
                          ),
                        ],
                        decoration: InputDecoration(
                          labelText: l10n?.modSqmUploadLabel ?? 'Upload (Mbps)',
                          hintText: 'e.g. 20',
                          suffixText: 'Mbps',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          isDense: true,
                        ),
                        onChanged: (_) {
                          if (_showZeroBandwidthError &&
                              _hasConfiguredBandwidth) {
                            setState(() => _showZeroBandwidthError = false);
                          } else {
                            setState(() {});
                          }
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: LuciSpacing.sm),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Enable queue immediately'),
                  subtitle: Text(
                    _enabled
                        ? 'Applies qdisc to kernel on save'
                        : 'Save disabled draft without starting shaping',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  value: _enabled,
                  onChanged: (val) => setState(() {
                    _enabled = val;
                    if (!val) _showZeroBandwidthError = false;
                  }),
                ),
                if (_enabled && !_hasConfiguredBandwidth) ...[
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color:
                          (_showZeroBandwidthError
                                  ? theme.colorScheme.errorContainer
                                  : LuciStatusColors.warning)
                              .withValues(
                                alpha: _showZeroBandwidthError ? 0.5 : 0.12,
                              ),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color:
                            (_showZeroBandwidthError
                                    ? theme.colorScheme.error
                                    : LuciStatusColors.warning)
                                .withValues(alpha: 0.45),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          _showZeroBandwidthError
                              ? Icons.error_outline_rounded
                              : Icons.info_outline_rounded,
                          size: 16,
                          color: _showZeroBandwidthError
                              ? theme.colorScheme.error
                              : LuciStatusColors.warningColor(context),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _showZeroBandwidthError
                                ? 'Enter a Download or Upload speed above 0 Mbps (~85-90% of line rate), or disable "Enable queue immediately" to save a draft.'
                                : 'Tip: Set Download and/or Upload to ~85-90% of your line rate. At 0 Mbps, OpenWrt disables kernel shaping.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: _showZeroBandwidthError
                                  ? theme.colorScheme.onErrorContainer
                                  : theme.colorScheme.onSurface,
                              fontWeight: _showZeroBandwidthError
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: Text(l10n?.actionCancel ?? 'Cancel'),
        ),
        FilledButton.icon(
          onPressed: _submit,
          icon: Icon(
            _enabled ? Icons.check_rounded : Icons.save_outlined,
            size: 18,
          ),
          label: Text(_enabled ? 'Create & Apply' : 'Save Draft'),
        ),
      ],
    );
  }
}
