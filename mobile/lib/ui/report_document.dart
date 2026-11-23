import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../data/mileage_models.dart';
import '../data/mileage_reports.dart';
import 'controller.dart';

/// The report uses bundled fonts and performs no network requests.
Future<Uint8List> mileagePdf(
  MileageSummary summary,
  DriverSettings settings,
) async {
  final regular = pw.Font.ttf(await rootBundle.load('assets/fonts/Vera.ttf'));
  final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/VeraBd.ttf'));
  final document = pw.Document(
    title: 'Miles by KC - Mileage journal',
    author: settings.driverName,
    subject: 'Business mileage and trip records',
  );
  final ink = PdfColor.fromHex('#173127');
  final muted = PdfColor.fromHex('#4E606A');
  final currency = summary.estimatedDeduction == null
      ? 'Unavailable: verify rates for the dates marked unknown.'
      : '\$${summary.estimatedDeduction!.toStringAsFixed(2)}';
  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(36),
      theme: pw.ThemeData.withFont(base: regular, bold: bold),
      header: (context) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(
            'Miles by KC',
            style: pw.TextStyle(
              fontSize: 21,
              fontWeight: pw.FontWeight.bold,
              color: ink,
            ),
          ),
          pw.Text(
            'Business mileage & trip records',
            style: pw.TextStyle(fontSize: 10, color: muted),
          ),
          pw.SizedBox(height: 12),
        ],
      ),
      footer: (context) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 10),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'Generated ${DateTime.now().toUtc().toIso8601String().substring(0, 16)} UTC',
              style: pw.TextStyle(fontSize: 8, color: muted),
            ),
            pw.Text(
              '${context.pageNumber} / ${context.pagesCount}',
              style: pw.TextStyle(fontSize: 8, color: muted),
            ),
          ],
        ),
      ),
      build: (context) => [
        pw.Text(
          '${shortDate(summary.from)} through ${shortDate(summary.to)}',
          style: pw.TextStyle(fontSize: 15, fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 7),
        pw.Text(
          'Driver: ${settings.driverName.isEmpty ? "Not supplied" : settings.driverName}',
        ),
        pw.Text(
          'Vehicle: ${settings.vehicle.isEmpty ? "See trip records" : settings.vehicle}',
        ),
        pw.SizedBox(height: 16),
        pw.Container(
          width: double.infinity,
          padding: const pw.EdgeInsets.all(12),
          decoration: pw.BoxDecoration(color: PdfColor.fromHex('#EDF5EF')),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                'Reviewed business miles: ${summary.reviewedBusinessMiles.toStringAsFixed(2)}',
                style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
              ),
              pw.SizedBox(height: 5),
              pw.Text('Estimated mileage deduction: $currency'),
              pw.Text('Rate method: ${summary.rateMode}'),
              pw.Text('${summary.reviewCount} record(s) need review.'),
            ],
          ),
        ),
        pw.SizedBox(height: 14),
        pw.Paragraph(
          text:
              'This is a mileage journal and deduction estimate, not a tax filing or tax savings calculation. '
              'Only completed, reviewed business trips contribute to totals. GPS distance is not a vehicle odometer. '
              'Keep supporting records, verify classifications, and retain annual vehicle odometer readings.',
          style: pw.TextStyle(fontSize: 9, color: muted),
        ),
        if (summary.rows.isEmpty) pw.Text('No trips in this date range.'),
        for (final row in summary.rows) ...[
          pw.SizedBox(height: 12),
          pw.Divider(color: PdfColor.fromHex('#D9E3DE')),
          pw.Text(
            '${row.date}  |  ${categoryLabel(row.trip.category)}  |  ${row.trip.miles.toStringAsFixed(2)} mi',
            style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
          ),
          pw.SizedBox(height: 5),
          pw.Text(
            'Source: ${distanceSourceLabel(row.trip.source)}'
            '${row.trip.correctedMiles == null ? "" : " (corrected total)"}',
            style: const pw.TextStyle(fontSize: 9),
          ),
          if (row.trip.odometerStart != null && row.trip.odometerEnd != null)
            pw.Text(
              'Vehicle odometer: ${row.trip.odometerStart!.toStringAsFixed(2)} to ${row.trip.odometerEnd!.toStringAsFixed(2)} mi',
              style: const pw.TextStyle(fontSize: 9),
            ),
          if (row.trip.vehicle.isNotEmpty)
            pw.Paragraph(
              text: 'Vehicle: ${row.trip.vehicle}',
              style: const pw.TextStyle(fontSize: 9),
            ),
          pw.Paragraph(
            text:
                'From: ${row.trip.startPlace.isEmpty ? "Not supplied" : row.trip.startPlace}',
            style: const pw.TextStyle(fontSize: 9),
          ),
          pw.Paragraph(
            text:
                'To / route: ${row.trip.endPlace.isEmpty ? "Not supplied" : row.trip.endPlace}',
            style: const pw.TextStyle(fontSize: 9),
          ),
          pw.Paragraph(
            text:
                'Purpose: ${row.trip.purpose.isEmpty ? "Not supplied" : row.trip.purpose}',
            style: const pw.TextStyle(fontSize: 9),
          ),
          if (row.trip.correctedMiles != null)
            pw.Paragraph(
              text: 'Correction: ${row.trip.correctionReason}',
              style: const pw.TextStyle(fontSize: 9),
            ),
          pw.Text(
            row.exclusionReason != null
                ? 'Excluded from business totals: ${row.exclusionReason}'
                : 'Business: ${row.businessMiles.toStringAsFixed(2)} mi; rate: '
                      '${row.rate == null ? "unknown" : "\$${row.rate!.toStringAsFixed(3)}/mi"}; estimate: '
                      '${row.estimatedDeduction == null ? "unavailable" : "\$${row.estimatedDeduction!.toStringAsFixed(2)}"}',
            style: pw.TextStyle(fontSize: 9, color: muted),
          ),
        ],
      ],
    ),
  );
  return document.save();
}
