import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../services/external_link_service.dart';

/// A slice of plain text or a clickable HTTP/HTTPS link within a description.
class DescriptionSegment {
  final String text;
  final String? url;

  const DescriptionSegment({
    required this.text,
    this.url,
  });

  bool get isLink => url != null;
}

final RegExp _httpUrlCandidateRe = RegExp(r'https?://[^\s<>"]+', caseSensitive: false);
const String _alwaysStripTrailing = ".,;:!?'";

int _countChar(String input, String ch) {
  int count = 0;
  for (int i = 0; i < input.length; i++) {
    if (input[i] == ch) count++;
  }
  return count;
}

String _stripTrailingPunctuation(String candidate) {
  var end = candidate.length;
  while (end > 0) {
    final ch = candidate[end - 1];
    final current = candidate.substring(0, end);
    final isUnconditional = _alwaysStripTrailing.contains(ch);
    final isUnbalancedClosing = (ch == ')' && _countChar(current, ')') > _countChar(current, '(')) ||
        (ch == ']' && _countChar(current, ']') > _countChar(current, '[')) ||
        (ch == '}' && _countChar(current, '}') > _countChar(current, '{'));
    if (!isUnconditional && !isUnbalancedClosing) break;
    end--;
  }
  return candidate.substring(0, end);
}

/// Splits [text] into alternating plain-text and validated HTTP/HTTPS link segments.
List<DescriptionSegment> parseHttpLinkSegments(String text) {
  if (text.isEmpty) return const [];

  final segments = <DescriptionSegment>[];
  var cursor = 0;

  for (final match in _httpUrlCandidateRe.allMatches(text)) {
    final raw = match.group(0)!;
    final cleaned = _stripTrailingPunctuation(raw);
    if (!ExternalLinkService.isAllowedHttpUrl(cleaned)) {
      continue;
    }

    if (match.start > cursor) {
      segments.add(DescriptionSegment(text: text.substring(cursor, match.start)));
    }
    segments.add(DescriptionSegment(text: cleaned, url: cleaned));

    final trailing = raw.substring(cleaned.length);
    if (trailing.isNotEmpty) {
      segments.add(DescriptionSegment(text: trailing));
    }
    cursor = match.end;
  }

  if (cursor < text.length) {
    segments.add(DescriptionSegment(text: text.substring(cursor)));
  }

  if (segments.isEmpty) {
    return [DescriptionSegment(text: text)];
  }
  return segments;
}

/// Selectable text widget that turns HTTP/HTTPS URLs into underlined tappable links.
class LinkifiedSelectableText extends StatefulWidget {
  final String text;
  final TextStyle? style;
  final TextStyle? linkStyle;
  final ValueChanged<String> onTapLink;

  const LinkifiedSelectableText({
    super.key,
    required this.text,
    this.style,
    this.linkStyle,
    required this.onTapLink,
  });

  @override
  State<LinkifiedSelectableText> createState() => _LinkifiedSelectableTextState();
}

class _LinkifiedSelectableTextState extends State<LinkifiedSelectableText> {
  final List<TapGestureRecognizer?> _recognizers = [];
  List<DescriptionSegment> _segments = const [];

  @override
  void initState() {
    super.initState();
    _rebuildSegments();
  }

  @override
  void didUpdateWidget(covariant LinkifiedSelectableText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _rebuildSegments();
    }
  }

  void _disposeRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer?.dispose();
    }
    _recognizers.clear();
  }

  void _rebuildSegments() {
    _disposeRecognizers();
    _segments = parseHttpLinkSegments(widget.text);
    for (final segment in _segments) {
      if (segment.isLink) {
        final url = segment.url!;
        _recognizers.add(TapGestureRecognizer()..onTap = () => widget.onTapLink(url));
      } else {
        _recognizers.add(null);
      }
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasLinks = _segments.any((s) => s.isLink);
    if (!hasLinks) {
      return SelectableText(
        widget.text,
        style: widget.style,
      );
    }

    final effectiveLinkStyle = widget.linkStyle ??
        (widget.style ?? const TextStyle()).copyWith(
          color: const Color(0xFF5EA8FF),
          decoration: TextDecoration.underline,
          decorationColor: const Color(0xFF5EA8FF),
        );

    final children = <InlineSpan>[];
    for (int i = 0; i < _segments.length; i++) {
      final segment = _segments[i];
      if (segment.isLink) {
        children.add(
          TextSpan(
            text: segment.text,
            style: effectiveLinkStyle,
            recognizer: _recognizers[i],
          ),
        );
      } else {
        children.add(TextSpan(text: segment.text));
      }
    }

    return SelectableText.rich(
      TextSpan(
        style: widget.style,
        children: children,
      ),
    );
  }
}
