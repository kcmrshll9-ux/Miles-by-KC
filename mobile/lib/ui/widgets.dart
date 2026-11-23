import 'package:flutter/material.dart';

const appBackground = Color(0xFF101923);
const appSurface = Color(0xFF192633);
const appBorder = Color(0xFF344957);
const appMint = Color(0xFFB9F4CF);
const appMuted = Color(0xFFB9C6CF);
const appAmber = Color(0xFFFFDC83);

ThemeData milesTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: appMint,
    brightness: Brightness.dark,
    surface: appSurface,
    primary: appMint,
    onPrimary: const Color(0xFF123825),
  );
  final buttonText = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
  ).textTheme.labelLarge!.copyWith(fontSize: 16, fontWeight: FontWeight.w700);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: appBackground,
    visualDensity: VisualDensity.standard,
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 52),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: buttonText,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 52),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
        side: const BorderSide(color: appBorder),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: const Color(0xFF12202B),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 17),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: appBorder),
      ),
      errorMaxLines: 3,
      helperMaxLines: 4,
    ),
    navigationBarTheme: const NavigationBarThemeData(
      backgroundColor: Color(0xFF14202B),
      indicatorColor: Color(0xFF2B493A),
      height: 80,
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

bool usesLargeText(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(14) > 21;

class PageHeading extends StatelessWidget {
  const PageHeading(this.eyebrow, this.title, this.description, {super.key});
  final String eyebrow;
  final String title;
  final String description;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8, bottom: 23),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          eyebrow,
          style: const TextStyle(
            fontSize: 11,
            letterSpacing: 1.2,
            color: appMint,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          title,
          style: const TextStyle(
            fontSize: 30,
            height: 1.12,
            letterSpacing: -0.8,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 9),
        Text(description, style: const TextStyle(color: appMuted, height: 1.5)),
      ],
    ),
  );
}

class SurfaceCard extends StatelessWidget {
  const SurfaceCard({
    required this.child,
    this.padding = const EdgeInsets.all(20),
    super.key,
  });
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Material(
      color: appSurface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: appBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(padding: padding, child: child),
    ),
  );
}

class NoticeCard extends StatelessWidget {
  const NoticeCard({
    required this.title,
    required this.message,
    this.warning = false,
    this.action,
    super.key,
  });
  final String title;
  final String message;
  final bool warning;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 16),
    padding: const EdgeInsets.all(17),
    decoration: BoxDecoration(
      color: warning ? const Color(0xFF302C22) : const Color(0xFF17252E),
      border: Border.all(color: warning ? const Color(0xFF79673F) : appBorder),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            color: warning ? appAmber : appMint,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 7),
        Text(
          message,
          style: const TextStyle(fontSize: 14, color: appMuted, height: 1.45),
        ),
        if (action != null) ...[const SizedBox(height: 10), action!],
      ],
    ),
  );
}

class KeyValueRow extends StatelessWidget {
  const KeyValueRow(this.label, this.value, {this.warning = false, super.key});
  final String label;
  final String value;
  final bool warning;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: LayoutBuilder(
      builder: (context, constraints) {
        if (MediaQuery.textScalerOf(context).scale(14) > 22) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: const TextStyle(color: appMuted, fontSize: 14),
              ),
              const SizedBox(height: 3),
              Text(
                value,
                style: TextStyle(
                  color: warning ? appAmber : null,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                label,
                style: const TextStyle(color: appMuted, fontSize: 14),
              ),
            ),
            const SizedBox(width: 12),
            Flexible(
              child: Text(
                value,
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: warning ? appAmber : null,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class RecordTag extends StatelessWidget {
  const RecordTag(this.label, {this.warning = false, super.key});
  final String label;
  final bool warning;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
    decoration: BoxDecoration(
      color: warning ? const Color(0xFF453E28) : const Color(0xFF263B46),
      borderRadius: BorderRadius.circular(7),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        color: warning ? appAmber : appMuted,
      ),
    ),
  );
}

class FormError extends StatelessWidget {
  const FormError(this.message, {super.key});
  final String? message;
  @override
  Widget build(BuildContext context) => message == null
      ? const SizedBox.shrink()
      : Semantics(
          liveRegion: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              message!,
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                height: 1.45,
              ),
            ),
          ),
        );
}

void showMessage(
  BuildContext context,
  String message, {
  SnackBarAction? action,
}) {
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(message),
      action: action,
      duration: Duration(seconds: action == null ? 6 : 12),
    ),
  );
}

String friendlyError(Object error) => error.toString().replaceFirst(
  RegExp(r'^(StateError:|Bad state:|Exception:|MileageException:)\s*'),
  '',
);

Rect? shareOrigin(BuildContext context) {
  final object = context.findRenderObject();
  if (object is RenderBox && object.hasSize) {
    return object.localToGlobal(Offset.zero) & object.size;
  }
  return null;
}
