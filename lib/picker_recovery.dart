/// Recovering a camera or gallery pick that Android lost when the host
/// process died before the result reached the app.
///
/// The package journals a pick before the platform picker opens. After a
/// restart the app can inspect that durable state and explicitly read the
/// lost picker result. A recovered payload is a candidate with zero or more
/// correlation contexts: the package never claims that the file is proven to
/// belong to a request. The application must check its account, draft and
/// field, show a preview and ask the user before accepting an association.
///
/// Android lost-data recovery needs one app-wide picker owner. Do not call
/// `image_picker` directly or create a second recovery owner in the same
/// process, even with a different storage root.
///
/// See `README.md` for the public contract and `example/` for a runnable
/// Android receipt app.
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
