/// Recovering a camera or gallery pick that Android lost when the host
/// process died before the result reached the app.
///
/// The package never claims that a recovered file is proven to belong to a
/// request. A recovered payload is a candidate with zero or more correlation
/// contexts, and the application must confirm an association with the user
/// before accepting it.
library;

export 'src/candidate.dart';
export 'src/coordinator/cleanup_report.dart';
export 'src/coordinator/recovery_report.dart';
export 'src/exceptions.dart';
export 'src/media.dart';
export 'src/pick_context.dart';
export 'src/pick_outcome.dart';
export 'src/pick_source.dart';
export 'src/picker_recovery.dart';
export 'src/resolution.dart';
