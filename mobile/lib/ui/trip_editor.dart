import 'package:flutter/material.dart';

import '../data/mileage_models.dart';
import 'controller.dart';
import 'widgets.dart';

class TripEditor extends StatefulWidget {
  const TripEditor({required this.controller, this.trip, super.key});
  final MileageController controller;
  final Trip? trip;

  @override
  State<TripEditor> createState() => _TripEditorState();
}

class _TripEditorState extends State<TripEditor> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _start;
  late final TextEditingController _end;
  late final TextEditingController _from;
  late final TextEditingController _to;
  late final TextEditingController _purpose;
  late final TextEditingController _vehicle;
  late final TextEditingController _corrected;
  late final TextEditingController _reason;
  late TripCategory _category;
  late DateTime _date;
  bool _reviewed = false;
  bool _correcting = false;
  bool _saving = false;
  bool _dirty = false;
  String? _error;
  bool get _isNew => widget.trip == null;
  bool get _wasCorrected => widget.trip?.correctedMiles != null;
  bool get _reopensGaps => _wasCorrected && !_correcting &&
      widget.controller.gaps.any((gap) =>
          gap.tripId == widget.trip!.id && gap.status == GapStatus.resolved);

  @override
  void initState() {
    super.initState();
    final trip = widget.trip;
    _start = TextEditingController(
      text: trip?.odometerStart?.toStringAsFixed(2) ?? '',
    );
    _end = TextEditingController(
      text: trip?.odometerEnd?.toStringAsFixed(2) ?? '',
    );
    _from = TextEditingController(text: trip?.startPlace ?? '');
    _to = TextEditingController(text: trip?.endPlace ?? '');
    _purpose = TextEditingController(text: trip?.purpose ?? '');
    _vehicle = TextEditingController(
      text: trip?.vehicle ?? widget.controller.settings.vehicle,
    );
    _corrected = TextEditingController(
      text: trip?.correctedMiles?.toString() ?? '',
    );
    _reason = TextEditingController(text: trip?.correctionReason ?? '');
    _category = trip?.category ?? TripCategory.uber;
    _date = trip == null ? DateTime.now() : DateTime.parse(trip.date);
    _reviewed = trip?.reviewed == true && trip?.reviewRequired == false;
    _correcting = _wasCorrected;
    for (final field in [
      _start,
      _end,
      _from,
      _to,
      _purpose,
      _vehicle,
      _corrected,
      _reason,
    ]) {
      field.addListener(() {
        _dirty = true;
      });
    }
  }

  @override
  void dispose() {
    for (final field in [
      _start,
      _end,
      _from,
      _to,
      _purpose,
      _vehicle,
      _corrected,
      _reason,
    ]) {
      field.dispose();
    }
    super.dispose();
  }

  String? _reading(String? value) {
    final number = double.tryParse(value?.trim() ?? '');
    if (number == null || !number.isFinite || number < 0) {
      return 'Enter a nonnegative reading, such as 42180.5.';
    }
    return null;
  }

  Future<void> _verifyWithOdometer() async {
    var startText = '', endText = '';
    final measured = widget.trip!.measuredMiles;
    final readings = await showDialog<({String total, String reason})>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, update) {
        final start = double.tryParse(startText.trim());
        final end = double.tryParse(endText.trim());
        final total = start != null && end != null && start.isFinite &&
            end.isFinite && start >= 0 && end >= start && end - start <= 5000
            ? end - start : null;
        final difference = total == null ? null : total - measured;
        return AlertDialog(
          scrollable: true,
          title: const Text('Verify with odometer'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Use readings from the start and end of this whole trip.'),
              TextField(
                key: const Key('verify-odometer-start'),
                decoration: const InputDecoration(labelText: 'Starting odometer (mi)'),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (value) => update(() => startText = value),
              ),
              TextField(
                key: const Key('verify-odometer-end'),
                decoration: const InputDecoration(labelText: 'Ending odometer (mi)'),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                onChanged: (value) => update(() => endText = value),
              ),
              const SizedBox(height: 12),
              Text('GPS recorded ${measured.toStringAsFixed(2)} mi.'),
              if (total != null && difference != null) ...[
                Text('Verified whole-trip total: ${total.toStringAsFixed(2)} mi'),
                Text(difference.abs() < .005
                    ? 'Matches the recorded GPS mileage.'
                    : '${difference.abs().toStringAsFixed(2)} mi ${difference > 0 ? 'more' : 'less'} than GPS across the whole trip.'),
              ] else if (startText.isNotEmpty && endText.isNotEmpty)
                const Text('Use nonnegative readings in order, up to 5,000 miles apart.'),
              if (_reason.text.trim().isNotEmpty)
                const Text('Using these readings replaces the correction reason in the editor.'),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(
              onPressed: total == null ? null : () => Navigator.pop(context, (
                total: total.toStringAsFixed(2),
                reason: 'Vehicle odometer for the whole trip: ${startText.trim()} to ${endText.trim()} mi.',
              )),
              child: const Text('Use total and readings'),
            ),
          ],
        );
      }),
    );
    if (!mounted || readings == null) return;
    setState(() {
      _corrected.text = readings.total;
      _reason.text = readings.reason;
    });
  }

  String? _businessRequired(String? value) =>
      !_isNew &&
          _reviewed &&
          isBusinessCategory(_category) &&
          (value?.trim().isEmpty ?? true)
      ? 'Required before reviewing a business trip.'
      : null;

  Future<void> _selectDate() async {
    final chosen = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
      helpText: 'Trip date',
    );
    if (chosen != null && mounted) {
      setState(() {
        _date = chosen;
        _dirty = true;
      });
    }
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    if (!_form.currentState!.validate()) return;
    if (_isNew && double.parse(_end.text) < double.parse(_start.text)) {
      setState(
        () => _error =
            'The ending odometer must be at least the starting reading.',
      );
      return;
    }
    if (_reviewed && _category == TripCategory.unclassified) {
      setState(
        () => _error =
            'Choose a classification before marking the trip reviewed.',
      );
      return;
    }
    if (_reviewed &&
        isBusinessCategory(_category) &&
        widget.trip?.source == TripSource.legacy &&
        !_correcting) {
      setState(
        () => _error =
            'Verify the imported distance: enter the full trip total and explain the supporting record before reviewing.',
      );
      return;
    }
    setState(() => _saving = true);
    try {
      if (_isNew) {
        await widget.controller.addManualTrip(
          ManualTripDraft(
            date: _date,
            odometerStart: double.parse(_start.text),
            odometerEnd: double.parse(_end.text),
            category: _category,
            purpose: _purpose.text.trim(),
            startPlace: _from.text.trim(),
            endPlace: _to.text.trim(),
            vehicle: _vehicle.text.trim(),
          ),
        );
      } else {
        await widget.controller.saveReview(
          TripReviewDraft(
            id: widget.trip!.id,
            category: _category,
            purpose: _purpose.text.trim(),
            startPlace: _from.text.trim(),
            endPlace: _to.text.trim(),
            vehicle: _vehicle.text.trim(),
            reviewed: _reviewed,
            date: widget.trip!.source == TripSource.manual ? _date : null,
            correctedMiles: _correcting ? double.parse(_corrected.text) : null,
            correctionReason: _correcting || _wasCorrected
                ? _reason.text.trim()
                : null,
            clearCorrection: _wasCorrected && !_correcting,
          ),
        );
      }
      if (mounted) {
        _dirty = false;
        Navigator.pop(context, 'saved');
      }
    } catch (error) {
      if (mounted) setState(() => _error = friendlyError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this trip?'),
        content: const Text(
          'It will be removed from totals. You can restore it from Deleted trips; the original record and audit history remain.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep trip'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete trip'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _saving = true);
    try {
      await widget.controller.deleteTrip(widget.trip!.id);
      if (mounted) {
        _dirty = false;
        Navigator.pop(context, 'deleted');
      }
    } catch (error) {
      if (mounted) setState(() => _error = friendlyError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<bool> _confirmDiscard() async {
    if (!_dirty) return true;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Discard unsaved changes?'),
            content: const Text(
              'Your saved mileage records will stay unchanged.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Keep editing'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Discard changes'),
              ),
            ],
          ),
        ) ??
        false;
  }

  @override
  Widget build(BuildContext context) {
    final trip = widget.trip;
    return PopScope(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, result) async {
        if (!didPop && !_saving && await _confirmDiscard() && context.mounted) {
          setState(() => _dirty = false);
          Navigator.pop(context);
        }
      },
      child: Scaffold(
        appBar: AppBar(title: Text(_isNew ? 'Add a trip' : 'Review trip')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Form(
                key: _form,
                child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    Text(
                      _isNew
                          ? 'From your vehicle’s odometer'
                          : '${trip!.date} · ${trip.miles.toStringAsFixed(2)} miles',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 9),
                    Text(
                      _isNew
                          ? 'Enter dashboard readings. The trip will be saved for review.'
                          : 'Check the purpose, places, classification, and distance before marking this record reviewed.',
                      style: const TextStyle(color: appMuted, height: 1.5),
                    ),
                    const SizedBox(height: 23),
                    if (trip?.needsDatedSplit(_category) == true)
                      const NoticeCard(
                        title: 'Split this record before tax reporting',
                        warning: true,
                        message:
                            'This drive crosses a tax year or mileage-rate boundary. Replace it with verified dated records for each part. Do not guess the split.',
                      ),
                    if (trip?.source == TripSource.legacy)
                      const NoticeCard(
                        title: 'Imported counter · verify source',
                        warning: true,
                        message:
                            'The older log does not identify whether these readings were GPS totals or a vehicle odometer. Enter a verified total and supporting reason before including a business trip in reports.',
                      ),
                    if (_isNew || trip?.source == TripSource.manual)
                      OutlinedButton.icon(
                        key: const Key('trip-date'),
                        onPressed: _saving ? null : _selectDate,
                        icon: const Icon(Icons.calendar_today_outlined),
                        label: Text('Date · ${shortDate(_date)}'),
                      ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<TripCategory>(
                      key: const Key('trip-category'),
                      initialValue: _category,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Classification',
                      ),
                      items: TripCategory.values
                          .map(
                            (category) => DropdownMenuItem(
                              value: category,
                              child: Text(categoryLabel(category)),
                            ),
                          )
                          .toList(),
                      onChanged: _saving
                          ? null
                          : (value) => setState(() {
                              _category = value!;
                              if (trip?.needsDatedSplit(_category) == true) {
                                _reviewed = false;
                              }
                              _dirty = true;
                            }),
                    ),
                    const SizedBox(height: 16),
                    if (_isNew) ...[
                      TextFormField(
                        key: const Key('odometer-start'),
                        controller: _start,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Vehicle odometer start (mi)',
                          hintText: '42180.5',
                        ),
                        validator: _reading,
                        enabled: !_saving,
                        textInputAction: TextInputAction.next,
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        key: const Key('odometer-end'),
                        controller: _end,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Vehicle odometer end (mi)',
                          hintText: '42215.0',
                        ),
                        validator: _reading,
                        enabled: !_saving,
                        textInputAction: TextInputAction.next,
                      ),
                      const SizedBox(height: 16),
                    ] else if (trip?.source == TripSource.manual)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: Text(
                          'Original vehicle readings: ${trip!.odometerStart?.toStringAsFixed(2)} to ${trip.odometerEnd?.toStringAsFixed(2)} mi',
                          style: const TextStyle(color: appMuted),
                        ),
                      ),
                    TextFormField(
                      key: const Key('trip-from'),
                      controller: _from,
                      decoration: const InputDecoration(
                        labelText: 'From',
                        hintText: 'Starting place',
                      ),
                      maxLength: 300,
                      validator: _businessRequired,
                      enabled: !_saving,
                      textInputAction: TextInputAction.next,
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      key: const Key('trip-to'),
                      controller: _to,
                      decoration: const InputDecoration(
                        labelText: 'To / route',
                        hintText: 'Destination or route',
                      ),
                      maxLength: 300,
                      validator: _businessRequired,
                      enabled: !_saving,
                      textInputAction: TextInputAction.next,
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      key: const Key('trip-purpose'),
                      controller: _purpose,
                      decoration: const InputDecoration(
                        labelText: 'Business purpose / notes',
                        hintText: 'What was this drive for?',
                      ),
                      maxLength: 2000,
                      minLines: 2,
                      maxLines: 5,
                      validator: _businessRequired,
                      enabled: !_saving,
                    ),
                    const SizedBox(height: 8),
                    TextFormField(
                      key: const Key('trip-vehicle'),
                      controller: _vehicle,
                      decoration: const InputDecoration(
                        labelText: 'Vehicle',
                        hintText: 'Vehicle and identifying detail',
                      ),
                      maxLength: 160,
                      enabled: !_saving,
                    ),
                    if (!_isNew) ...[
                      const Divider(height: 28),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Correct the total miles'),
                        subtitle: const Text(
                          'The original recorded distance is retained.',
                        ),
                        value: _correcting,
                        onChanged: _saving
                            ? null
                            : (value) => setState(() {
                                _correcting = value;
                                if (_reopensGaps) _reviewed = false;
                                _dirty = true;
                              }),
                      ),
                      if (_correcting) ...[
                        if (trip?.source == TripSource.gps)
                          OutlinedButton(
                            onPressed: _saving ? null : _verifyWithOdometer,
                            child: const Text('Verify with odometer'),
                          ),
                        const SizedBox(height: 12),
                        TextFormField(
                          key: const Key('corrected-miles'),
                          controller: _corrected,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Verified total for this trip (mi)',
                            helperText:
                                'Enter the full trip total, not extra miles.',
                          ),
                          validator: (value) {
                            final error = _reading(value);
                            if (error != null) return error;
                            return double.parse(value!) > 5000
                                ? 'Use a total of 5,000 miles or less.'
                                : null;
                          },
                          enabled: !_saving,
                        ),
                      ],
                      if (_correcting || _wasCorrected) ...[
                        const SizedBox(height: 16),
                        TextFormField(
                          key: const Key('correction-reason'),
                          controller: _reason,
                          decoration: InputDecoration(
                            labelText: _correcting
                                ? 'Correction reason / supporting record'
                                : 'Why restore the original miles?',
                          ),
                          maxLength: 500,
                          minLines: 2,
                          maxLines: 4,
                          enabled: !_saving,
                          validator: (value) => (value?.trim().length ?? 0) < 3
                              ? 'Explain how you verified the distance.'
                              : null,
                        ),
                      ],
                      const SizedBox(height: 12),
                      CheckboxListTile(
                        key: const Key('mark-reviewed'),
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: const Text('I verified this trip'),
                        subtitle: Text(
                          _reopensGaps
                              ? 'Removing the verified total reopens its GPS gaps for review.'
                              : 'Classification, places, purpose, and mileage are correct.',
                        ),
                        value: _reviewed,
                        onChanged: _saving || _reopensGaps ||
                                trip?.needsDatedSplit(_category) == true
                            ? null
                            : (value) => setState(() {
                                _reviewed = value!;
                                _dirty = true;
                              }),
                      ),
                    ],
                    FormError(_error),
                    const SizedBox(height: 15),
                    FilledButton.icon(
                      key: const Key('save-trip'),
                      onPressed: _saving ? null : _save,
                      icon: _saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.check),
                      label: Text(
                        _saving
                            ? 'Saving…'
                            : _isNew
                            ? 'Save trip for review'
                            : 'Save review',
                      ),
                    ),
                    if (!_isNew) ...[
                      const SizedBox(height: 14),
                      TextButton.icon(
                        key: const Key('delete-trip'),
                        onPressed: _saving ? null : _delete,
                        icon: const Icon(Icons.delete_outline),
                        label: const Text('Delete trip'),
                      ),
                    ],
                    const SizedBox(height: 30),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
