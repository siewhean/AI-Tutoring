/// The review items the screen can show: held out bank items of a signed content pack, rendered
/// locally from `review.item` and their params (pack text only, no network).
library;

import 'package:education_protocol/education_protocol.dart';

class ReviewBank {
  /// [items] maps an item ID to the `review.item` params for [pack]'s card.
  /// [equations] maps an item ID to its raw equation text (for `question.confirmed_text`).
  ReviewBank(this.pack, Map<String, Map<String, Object>> items, [Map<String, String> equations = const {}])
      : _items = Map.of(items),
        _equations = Map.of(equations);

  /// Reads `review_bank` from the pack.
  factory ReviewBank.fromPack(ContentPack pack) {
    final bank = (pack.doc['review_bank'] as List?) ?? const [];
    final items = <String, Map<String, Object>>{};
    final equations = <String, String>{};
    for (final item in bank.cast<Map>()) {
      if (item['slot'] == 'review.item') {
        final id = item['item_id'] as String;
        items[id] = (item['params'] as Map).cast<String, Object>();
        final text = item['text'];
        if (text is String) equations[id] = text;
      }
    }
    return ReviewBank(pack, items, equations);
  }

  static const slot = 'review.item';

  final ContentPack pack;
  final Map<String, Map<String, Object>> _items;
  final Map<String, String> _equations;

  /// Item IDs by concept, in the shape [ReviewQueueController] takes as its item bank.
  Map<String, List<String>> get idsByConcept =>
      {pack.cardId: _items.keys.toList()};

  /// The text the student sees for [itemId] of [conceptId], or null when this bank has no such
  /// item. Throws [ContractError] if the pack refuses the reference.
  String? render(String conceptId, String itemId) {
    final params = _items[itemId];
    if (conceptId != pack.cardId || params == null) return null;
    return pack.render(pack.ref(slot, params));
  }

  /// The raw equation text for [itemId] of [conceptId], suitable for `question.confirmed_text`.
  String? equationText(String conceptId, String itemId) {
    final params = _items[itemId];
    if (conceptId != pack.cardId || params == null) return null;
    final raw = _equations[itemId];
    if (raw != null) return raw;
    final a = params['a'], b = params['b'], c = params['c'], v = params['v'];
    return a != null && b != null && c != null && v != null ? '$a$v + $b = $c' : null;
  }
}
