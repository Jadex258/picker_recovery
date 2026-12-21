import 'dart:async';

import 'package:flutter/material.dart';
import 'package:picker_recovery/picker_recovery.dart';

import 'models.dart';
import 'receipt_controller.dart';

/// Material app for the receipt example.
class ReceiptApp extends StatelessWidget {
  const ReceiptApp({required this.controller, super.key});

  final ReceiptController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Receipt recovery',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF00696D),
        useMaterial3: true,
      ),
      home: ReceiptHome(controller: controller),
    );
  }
}

/// One screen that shows the host draft, picker actions and unresolved work.
class ReceiptHome extends StatefulWidget {
  const ReceiptHome({required this.controller, super.key});

  final ReceiptController controller;

  @override
  State<ReceiptHome> createState() => _ReceiptHomeState();
}

class _ReceiptHomeState extends State<ReceiptHome> {
  ReceiptController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_onChanged);
    controller.start();
  }

  @override
  void dispose() {
    controller.removeListener(_onChanged);
    unawaited(controller.releaseOwner());
    super.dispose();
  }

  void _onChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Receipt recovery'),
        actions: <Widget>[
          IconButton(
            onPressed: controller.busy ? null : controller.checkForLostData,
            tooltip: 'Check for a lost pick',
            icon: const Icon(Icons.restore),
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            return SingleChildScrollView(
              padding: EdgeInsets.all(constraints.maxWidth < 400 ? 12 : 20),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      _header(context),
                      const SizedBox(height: 12),
                      _draftSelector(context),
                      const SizedBox(height: 12),
                      _actions(context),
                      if (controller.busy) ...<Widget>[
                        const SizedBox(height: 12),
                        LinearProgressIndicator(
                          semanticsLabel: controller.actionLabel ?? 'Working',
                        ),
                        const SizedBox(height: 4),
                        Text(
                          controller.actionLabel ?? 'Working',
                          key: const Key('busy-label'),
                        ),
                      ],
                      const SizedBox(height: 12),
                      _messages(context),
                      if (controller.ephemeralPath != null) ...<Widget>[
                        const SizedBox(height: 12),
                        _ephemeralCard(context),
                      ],
                      if (controller.pendingPicks.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 12),
                        _pendingCard(context),
                      ],
                      if (controller.candidates.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 12),
                        Text(
                          'Recovered images',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        for (final CandidateView view
                            in controller.candidates) ...<Widget>[
                          const SizedBox(height: 8),
                          _candidateCard(context, view),
                        ],
                      ],
                      const SizedBox(height: 12),
                      _attachmentsCard(context),
                      const SizedBox(height: 12),
                      _retainedCard(context),
                      const SizedBox(height: 12),
                      _explanation(context),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final HostState? host = controller.host;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Attach one receipt to one expense draft.',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              'The active draft is ${controller.activeDraft.title} '
              '(${controller.activeDraft.amount}).',
            ),
            if (host != null) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                'Host install ${_short(host.installId)}. '
                'This identity is checked before attaching.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _draftSelector(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text('Active draft', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: <Widget>[
            for (final ExpenseDraft draft in controller.drafts)
              ChoiceChip(
                key: Key('draft-chip-${draft.id}'),
                label: Text('${draft.title} · ${draft.amount}'),
                selected: controller.activeDraft.id == draft.id,
                onSelected: controller.busy
                    ? null
                    : (bool selected) {
                        if (selected) {
                          controller.selectDraft(draft.id);
                        }
                      },
              ),
          ],
        ),
      ],
    );
  }

  Widget _actions(BuildContext context) {
    final bool disabled = controller.busy || !controller.initialized;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        FilledButton.tonalIcon(
          key: const Key('pick-gallery'),
          onPressed: disabled
              ? null
              : () => controller.pick(PickSource.gallery),
          icon: const Icon(Icons.photo_library_outlined),
          label: const Text('Attach receipt (gallery)'),
        ),
        FilledButton.tonalIcon(
          key: const Key('pick-camera'),
          onPressed: disabled ? null : () => controller.pick(PickSource.camera),
          icon: const Icon(Icons.photo_camera_outlined),
          label: const Text('Attach receipt (camera)'),
        ),
        OutlinedButton.icon(
          key: const Key('check-lost'),
          onPressed: disabled ? null : controller.checkForLostData,
          icon: const Icon(Icons.restore),
          label: const Text('Check for lost pick'),
        ),
        if (controller.pendingPicks.isNotEmpty)
          TextButton.icon(
            key: Key('abandon-${controller.pendingPicks.first.requestId}'),
            onPressed: disabled
                ? null
                : () => _confirmAbandon(
                    context,
                    controller.pendingPicks.first.requestId,
                  ),
            icon: const Icon(Icons.link_off),
            label: const Text('Abandon pending request'),
          ),
      ],
    );
  }

  Widget _messages(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (controller.status != null)
          _message(
            context,
            key: const Key('status-text'),
            text: controller.status!,
            color: theme.colorScheme.secondaryContainer,
            icon: Icons.info_outline,
          ),
        if (controller.error != null)
          _message(
            context,
            key: const Key('error-text'),
            text: controller.error!,
            color: theme.colorScheme.errorContainer,
            icon: Icons.error_outline,
          ),
        if (controller.storageError != null) ...<Widget>[
          _message(
            context,
            key: const Key('storage-text'),
            text: controller.storageError!,
            color: theme.colorScheme.errorContainer,
            icon: Icons.storage,
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: controller.busy ? null : controller.repairFromBackup,
              child: const Text('Repair from backup'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _message(
    BuildContext context, {
    required Key key,
    required String text,
    required Color color,
    required IconData icon,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: color,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(icon, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text(text, key: key)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _ephemeralCard(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Picker returned a temporary copy',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            if (controller.ephemeralPreview != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.memory(
                  controller.ephemeralPreview!,
                  height: 160,
                  fit: BoxFit.cover,
                ),
              ),
            const SizedBox(height: 8),
            const Text(
              'This path belongs to the picker cache. Save it into '
              'host-owned storage to keep it.',
            ),
            const SizedBox(height: 8),
            FilledButton(
              key: const Key('ephemeral-save'),
              onPressed: controller.busy
                  ? null
                  : controller.saveEphemeralToDraft,
              child: Text('Save to ${controller.activeDraft.title}'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pendingCard(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Pending pick requests',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            const Text(
              'An empty check is not a cancellation. Pending work stays '
              'until it is recovered, abandoned or replaced by a decision.',
            ),
            for (final PendingPick pick in controller.pendingPicks)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.hourglass_empty),
                title: Text(pick.context.key),
                subtitle: Text(
                  'Request ${_short(pick.requestId)} · '
                  '${pick.source.name} · expires '
                  '${pick.expiresAt.toLocal()}',
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _candidateCard(BuildContext context, CandidateView view) {
    final RecoveredCandidate candidate = view.candidate;
    final ThemeData theme = Theme.of(context);
    final bool canAttach = view.isComplete && view.selectedRequestId != null;
    return Card(
      key: Key('candidate-${candidate.id}'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'Recovered image ${_short(candidate.id)}',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                Chip(label: Text(candidate.outcome.name)),
              ],
            ),
            const SizedBox(height: 4),
            Text('Copy: ${candidate.copyState.name}'),
            if (candidate.candidateContexts.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text(
                  'No request context. The app cannot attach this image to '
                  'a draft. Keep a copy or discard it.',
                ),
              )
            else ...<Widget>[
              const SizedBox(height: 4),
              const Text(
                'Choose a request context. A context is a hint, not proof.',
              ),
              RadioGroup<String>(
                groupValue: view.selectedRequestId,
                onChanged: controller.busy
                    ? (String? value) {}
                    : (String? value) {
                        if (value != null) {
                          controller.selectContext(candidate.id, value);
                        }
                      },
                child: Column(
                  children: <Widget>[
                    for (final CandidateContext candidateContext
                        in candidate.candidateContexts)
                      Semantics(
                        label:
                            'Request context '
                            '${candidateContext.requestId} for '
                            '${candidateContext.contextKey}',
                        child: RadioListTile<String>(
                          key: Key('context-${candidateContext.requestId}'),
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          value: candidateContext.requestId,
                          title: Text(
                            '${candidateContext.contextKey} · '
                            '${_short(candidateContext.requestId)}',
                          ),
                          subtitle: Text(
                            candidateContext.isExpiredAt(DateTime.now().toUtc())
                                ? 'Expired request'
                                : 'Request still inside its time window',
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 8),
            if (view.isComplete)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  OutlinedButton.icon(
                    onPressed: controller.busy
                        ? null
                        : () => controller.loadPreview(candidate.id),
                    icon: const Icon(Icons.visibility_outlined),
                    label: const Text('Load preview'),
                  ),
                  FilledButton.icon(
                    key: Key('attach-${candidate.id}'),
                    onPressed: controller.busy || !canAttach
                        ? null
                        : () => _confirmAttach(context, view),
                    icon: const Icon(Icons.attach_file),
                    label: const Text('Attach to active draft'),
                  ),
                  TextButton.icon(
                    key: Key('retain-${candidate.id}'),
                    onPressed: controller.busy
                        ? null
                        : () => controller.retain(candidate.id),
                    icon: const Icon(Icons.save_alt),
                    label: const Text('Keep a copy'),
                  ),
                ],
              )
            else
              const Text(
                'No complete copy. Attaching and keeping are unavailable. '
                'Discard, or check again if the picker source still exists.',
              ),
            if (view.previewError != null)
              Text(
                view.previewError!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            if (view.preview != null) ...<Widget>[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.memory(
                  view.preview!,
                  height: 160,
                  fit: BoxFit.cover,
                ),
              ),
            ],
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: Key('discard-${candidate.id}'),
                onPressed: controller.busy
                    ? null
                    : () => _confirmDiscard(context, candidate.id),
                icon: const Icon(Icons.delete_outline),
                label: const Text('Discard'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _attachmentsCard(BuildContext context) {
    final List<AttachmentRecord> records = controller.activeAttachments;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Saved receipts for ${controller.activeDraft.title}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 4),
            if (records.isEmpty)
              const Text(
                'None yet. A receipt is saved here before a recovered image '
                'is accepted.',
              )
            else
              for (final AttachmentRecord record in records)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.receipt_long),
                  title: Text('${record.length} bytes · ${record.source}'),
                  subtitle: Text(
                    '${record.relativePath} · saved '
                    '${record.savedAt.toLocal()}',
                  ),
                ),
          ],
        ),
      ),
    );
  }

  Widget _retainedCard(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('Kept copies', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            const Text(
              'Retain transfers the file to the host and never deletes it. '
              'The full reference, including the owner id, is saved here. '
              'A path and length alone are not a read handle.',
            ),
            for (final RetainedReference reference in controller.retained)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.inventory_2_outlined),
                title: Text(
                  '${reference.length} bytes · '
                  'owner ${reference.ownerId == null ? 'missing' : _short(reference.ownerId!)}',
                ),
                subtitle: Text(
                  '${reference.relativePath} · kept '
                  '${reference.retainedAt.toLocal()}',
                ),
                trailing: TextButton(
                  onPressed: controller.busy
                      ? null
                      : () => controller.readRetained(reference),
                  child: const Text('Verify'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _explanation(BuildContext context) {
    return Card(
      child: ExpansionTile(
        title: const Text('How decisions and ownership work'),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: <Widget>[
          const Text(
            'Accept attaches the recovered image to one explicitly chosen '
            'request and deletes the package copy after the decision is '
            'persisted. Discard rejects it and also deletes the package copy. '
            'Retain keeps the file and hands ownership to you, but it does not '
            'close the pending request: accept, discard or abandon that '
            'request separately.',
          ),
          const SizedBox(height: 8),
          const Text(
            'If the app dies after the image_picker plugin consumes the '
            'result but before the durable copy is committed, the image can '
            'be lost. There is no exactly-once promise and no retry of the '
            'copy after a restart. A recovered file is a candidate, never a '
            'proven match. The readability probe is not a lock, and the owner '
            'id is identity, not authentication.',
          ),
          const SizedBox(height: 8),
          Text(
            'Kept references: ${controller.retained.length}. '
            'Unresolved candidates: ${controller.candidates.length}. '
            'Pending requests: ${controller.pendingPicks.length}.',
          ),
        ],
      ),
    );
  }

  Future<void> _confirmAttach(BuildContext context, CandidateView view) async {
    final String requestId = view.selectedRequestId!;
    final ExpenseDraft draft = controller.activeDraft;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Attach recovered receipt?'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text('Intended draft: ${draft.title} (${draft.id})'),
              const SizedBox(height: 4),
              const Text('Intended field: receipt'),
              const SizedBox(height: 4),
              Text('Chosen request: $requestId'),
              const SizedBox(height: 4),
              Text('Recovered image: ${view.candidate.id}'),
              const SizedBox(height: 8),
              const Text(
                'The host identity, active draft, draft revision and request '
                'window are checked again before anything is attached.',
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm-attach'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Attach'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await controller.confirmAttach(view.candidate.id);
    }
  }

  Future<void> _confirmDiscard(BuildContext context, String candidateId) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Discard recovered image?'),
        content: const Text(
          'The package copy is deleted after the decision is saved. '
          'This cannot be undone.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm-discard'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await controller.discard(candidateId);
    }
  }

  Future<void> _confirmAbandon(BuildContext context, String requestId) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('Abandon pending request?'),
        content: const Text(
          'The request stops blocking a new pick. An outstanding recovered '
          'image is not resolved by this.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm-abandon'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Abandon'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await controller.abandonPending(requestId);
    }
  }

  String _short(String value) =>
      value.length <= 12 ? value : '${value.substring(0, 12)}…';
}
