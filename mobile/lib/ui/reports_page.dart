import 'package:flutter/material.dart';

import '../data/mileage_reports.dart';
import 'controller.dart';
import 'widgets.dart';

enum _Period { month, lastMonth, year, lastYear, custom }

class ReportsPage extends StatefulWidget {
  const ReportsPage({
    required this.controller,
    required this.onReview,
    super.key,
  });
  final MileageController controller;
  final VoidCallback onReview;

  @override
  State<ReportsPage> createState() => _ReportsPageState();
}

class _ReportsPageState extends State<ReportsPage> {
  late DateTime _from;
  late DateTime _to;
  _Period _period = _Period.month;
  bool _busy = false;
  String? _error;
  String? _status;

  @override
  void initState() {
    super.initState();
    _setPeriod(_Period.month);
  }

  void _setPeriod(_Period value) {
    final now = DateTime.now();
    _period = value;
    switch (value) {
      case _Period.month:
        _from = DateTime(now.year, now.month);
        _to = DateTime(now.year, now.month, now.day);
      case _Period.lastMonth:
        _from = DateTime(now.year, now.month - 1);
        _to = DateTime(now.year, now.month, 0);
      case _Period.year:
        _from = DateTime(now.year);
        _to = DateTime(now.year, now.month, now.day);
      case _Period.lastYear:
        _from = DateTime(now.year - 1);
        _to = DateTime(now.year - 1, 12, 31);
      case _Period.custom:
        break;
    }
  }

  Future<void> _pickDate(bool start) async {
    final selected = await showDatePicker(
      context: context,
      initialDate: start ? _from : _to,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      helpText: start ? 'Report start date' : 'Report end date',
    );
    if (selected != null && mounted) {
      setState(() {
        _period = _Period.custom;
        if (start) {
          _from = selected;
        } else {
          _to = selected;
        }
        _error = null;
        _status = null;
      });
    }
  }

  Future<void> _export(ReportFormat format, BuildContext originContext) async {
    setState(() {
      _error = null;
      _status = null;
    });
    if (_from.isAfter(_to)) {
      setState(() => _error = 'Choose a start date on or before the end date.');
      return;
    }
    final origin = shareOrigin(originContext);
    setState(() => _busy = true);
    try {
      final receipt = await widget.controller.shareReport(
        format,
        _from,
        _to,
        shareOrigin: origin,
      );
      if (mounted) setState(() => _status = receipt.message);
    } catch (error) {
      if (mounted) setState(() => _error = friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _backup(BuildContext originContext) async {
    final origin = shareOrigin(originContext);
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      final receipt = await widget.controller.shareBackup(shareOrigin: origin);
      if (mounted) setState(() => _status = receipt.message);
    } catch (error) {
      if (mounted) setState(() => _error = friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    final allowed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Merge a backup into this log?'),
        content: const Text(
          'Choose a Miles by KC JSON backup, including an older browser log converted with the migration tool. New record IDs are added. Existing records stay unchanged, and any conflicts are listed. A raw SQLite file needs conversion first.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Choose backup'),
          ),
        ],
      ),
    );
    if (allowed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      final result = await widget.controller.importBackup();
      if (!mounted) return;
      setState(() => _busy = false);
      if (result == null) {
        setState(
          () => _status = 'Import canceled. Your records are unchanged.',
        );
      } else {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(
              result.hasConflicts
                  ? 'Imported with conflicts to review'
                  : 'Backup merged',
            ),
            content: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${result.addedTrips} trips added\n${result.addedRecords} capture records added\n${result.addedGaps} gaps added\n${result.addedAuditEntries} audit entries added\n${result.skippedExisting} existing records kept',
                  ),
                  if (result.hasConflicts) ...[
                    const SizedBox(height: 16),
                    const Text(
                      'These conflicts did not overwrite your existing records:',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    ...result.conflicts.map(
                      (conflict) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: SelectableText(conflict),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Done'),
              ),
            ],
          ),
        );
      }
    } catch (error) {
      if (mounted) setState(() => _error = friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final validRange = !_from.isAfter(_to);
    final summary = validRange
        ? buildMileageSummary(
            widget.controller.visibleTrips,
            from: _from,
            to: _to,
            settings: widget.controller.settings,
          )
        : null;
    final busy = _busy || widget.controller.working;
    final active =
        widget.controller.activeTrip != null ||
        widget.controller.tracker.running;
    return ListView(
      key: const PageStorageKey('reports-page'),
      padding: const EdgeInsets.all(20),
      children: [
        const PageHeading(
          'YOUR RECORDS, READY TO GO',
          'Reports & backup',
          'Export a clear journal. Keep a copy you control.',
        ),
        SurfaceCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Mileage report',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 20),
              DropdownButtonFormField<_Period>(
                key: ValueKey(_period),
                initialValue: _period,
                decoration: const InputDecoration(labelText: 'Period'),
                isExpanded: true,
                items: const [
                  DropdownMenuItem(
                    value: _Period.month,
                    child: Text('This month'),
                  ),
                  DropdownMenuItem(
                    value: _Period.lastMonth,
                    child: Text('Last month'),
                  ),
                  DropdownMenuItem(
                    value: _Period.year,
                    child: Text('This year'),
                  ),
                  DropdownMenuItem(
                    value: _Period.lastYear,
                    child: Text('Last year'),
                  ),
                  DropdownMenuItem(
                    value: _Period.custom,
                    child: Text('Custom dates'),
                  ),
                ],
                onChanged: busy
                    ? null
                    : (value) => setState(() {
                        _setPeriod(value!);
                        _error = null;
                        _status = null;
                      }),
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                key: const Key('report-from'),
                onPressed: busy ? null : () => _pickDate(true),
                icon: const Icon(Icons.calendar_today_outlined),
                label: Text('From · ${shortDate(_from)}'),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const Key('report-to'),
                onPressed: busy ? null : () => _pickDate(false),
                icon: const Icon(Icons.calendar_today_outlined),
                label: Text('Through · ${shortDate(_to)}'),
              ),
              const SizedBox(height: 14),
              const Text(
                'Trip dates stay in the local date recorded at capture; traveling does not shift old records.',
                style: TextStyle(fontSize: 12, color: appMuted, height: 1.5),
              ),
              const Divider(height: 32),
              KeyValueRow(
                'Reviewed business miles',
                summary?.reviewedBusinessMiles.toStringAsFixed(2) ?? '—',
              ),
              KeyValueRow(
                'Estimated deduction',
                summary == null
                    ? '—'
                    : summary.estimatedDeduction == null
                    ? 'Rate needs verification'
                    : '\$${summary.estimatedDeduction!.toStringAsFixed(2)}',
              ),
              const Text(
                'A deduction estimate is not tax savings.',
                style: TextStyle(color: appMuted, fontSize: 12),
              ),
              if (summary != null && summary.reviewCount > 0) ...[
                const SizedBox(height: 14),
                TextButton.icon(
                  onPressed: widget.onReview,
                  icon: const Icon(Icons.fact_check_outlined),
                  label: Text('${summary.reviewCount} record(s) need review'),
                ),
              ],
              const SizedBox(height: 18),
              Builder(
                builder: (origin) => FilledButton.icon(
                  key: const Key('share-pdf'),
                  onPressed: busy
                      ? null
                      : () => _export(ReportFormat.pdf, origin),
                  icon: const Icon(Icons.picture_as_pdf_outlined),
                  label: const Text('Share PDF report'),
                ),
              ),
              const SizedBox(height: 12),
              Builder(
                builder: (origin) => OutlinedButton.icon(
                  key: const Key('share-csv'),
                  onPressed: busy
                      ? null
                      : () => _export(ReportFormat.csv, origin),
                  icon: const Icon(Icons.table_view_outlined),
                  label: const Text('Share CSV spreadsheet'),
                ),
              ),
            ],
          ),
        ),
        const NoticeCard(
          title: 'Review first. Export second.',
          message:
              'Only completed, reviewed business trips contribute to deduction totals. Personal, commuting, unclassified, and unresolved-gap records are excluded. Keep annual vehicle odometer readings and supporting records.',
        ),
        SurfaceCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Protect your records',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 10),
              const Text(
                'A full backup includes your saved trips, capture evidence, corrections, and audit history. Keep it somewhere private.',
                style: TextStyle(color: appMuted, height: 1.5),
              ),
              const SizedBox(height: 18),
              Builder(
                builder: (origin) => OutlinedButton.icon(
                  key: const Key('export-backup'),
                  onPressed: busy ? null : () => _backup(origin),
                  icon: const Icon(Icons.save_alt),
                  label: const Text('Export full backup'),
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const Key('import-backup'),
                onPressed: busy || active ? null : _import,
                icon: const Icon(Icons.file_open_outlined),
                label: const Text('Import a backup'),
              ),
              const SizedBox(height: 12),
              Text(
                active
                    ? 'End the active shift before importing. For a complete backup, also end the shift so its final captures are included.'
                    : 'Import merges new IDs; it never replaces your existing log. A CSV report is not a full backup.',
                style: const TextStyle(
                  fontSize: 12,
                  color: appMuted,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
        if (busy)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: LinearProgressIndicator(),
          ),
        FormError(_error),
        if (_status != null)
          Semantics(
            liveRegion: true,
            child: NoticeCard(title: 'Export status', message: _status!),
          ),
        const SizedBox(height: 30),
      ],
    );
  }
}
