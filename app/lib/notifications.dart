import 'src/rust/api/engine.dart';

/// A transfer in the notifications of a phone. [title] and [text] make a
/// sentence. [percent] is null while nothing can be told.
typedef TransferNote = ({
  int number,
  String title,
  String text,
  int? percent,
  bool canPause,
  bool canCancel,
});

/// Files that another device wants to send, with buttons for the answer.
typedef OfferNote = ({int number, String title, String text});

/// The notifications of a phone. The buttons in them lead to
/// `AppState.notificationPressed`.
abstract interface class PhoneNotifications {
  /// Also keeps the app running in the background, until called with none.
  Future<void> showTransfers(List<TransferNote> notes);

  Future<void> showOffers(List<OfferNote> notes);

  /// Whether the user has not yet been asked to allow notifications.
  Future<bool> mustAsk();

  /// What the user said to the explanation. Asks the system only after a yes.
  Future<void> answer({required bool yes});
}

String offerTitle(AppEvent offer) {
  final what = offer.count == 1 ? 'a file' : '${offer.count} files';
  return '${offer.peer} wants to send you $what';
}
