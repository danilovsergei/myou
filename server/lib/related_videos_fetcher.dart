import 'innertube_client.dart';

export 'innertube_auth.dart' hide InnertubeAuthException;
export 'innertube_client.dart';
export 'innertube_parsers.dart';

/// Compatibility alias for callers/tests referencing the legacy class name.
typedef InnertubeRelatedVideosFetcher = InnertubeClient;
