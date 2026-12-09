/// The review items the screen can show: held out bank items of a signed content pack, rendered
/// locally from `review.item` and their params (pack text only, no network).
library;

import 'package:education_protocol/education_protocol.dart';

class ReviewBank {
  /// [items] maps an item ID to the `review.item` params for [pack]'s card.
  ReviewBank(this.pack, Map<String, Map<String, Object>> items)
      : _items = Map.of(items);

  /// Reads `review_bank` from the pack.
  factory ReviewBank.fromPack(ContentPack pack) {
    final bank = (pack.doc['review_bank'] as List?) ?? const [];
    return ReviewBank(pack, {
      for (final item in bank.cast<Map>())
        if (item['slot'] == 'review.item')
          item['item_id'] as String:
              (item['params'] as Map).cast<String, Object>(),
    });
  }

  static const slot = 'review.item';

  final ContentPack pack;
  final Map<String, Map<String, Object>> _items;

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
}
