import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:neutrawise/data/sync/sync_manager.dart';
import 'package:neutrawise/domain/models/daily_log.dart';

void main() {
  const log = DailyLog(
    userId: 'user-1',
    date: '2026-12-22',
    transportEntries: [TransportEntry(mode: 'bus', distanceKm: 8)],
    foodEntries: [
      FoodEntry(
        mealSlot: 'Lunch',
        foodName: 'Daal',
        category: 'legumes_dried',
        servingSize: 'medium',
        grams: 250,
      ),
    ],
    energyConfirmed: true,
  );

  group('StoredLog', () {
    test('a log saved as pending reads back as pending', () {
      final stored = StoredLog.decode(StoredLog.encode(log, StoredLog.pending));

      expect(stored.syncStatus, StoredLog.pending);
      expect(stored.transportEntries.single.distanceKm, 8);
      expect(stored.foodEntries.single.foodName, 'Daal');
      expect(stored.energyConfirmed, isTrue);
    });

    test('a log marked synced reads back as synced (not re-uploaded)', () {
      final stored = StoredLog.decode(StoredLog.encode(log, StoredLog.synced));

      expect(stored.syncStatus, StoredLog.synced);
    });

    test('the status survives a pending -> synced round trip', () {
      final pending = StoredLog.decode(
        StoredLog.encode(log, StoredLog.pending),
      );
      final synced = StoredLog.decode(
        StoredLog.encode(pending, StoredLog.synced),
      );

      expect(synced.syncStatus, StoredLog.synced);
      expect(synced, log.copyWith(syncStatus: StoredLog.synced));
    });

    test('entries from older app versions (bare log JSON) count as synced', () {
      // Before this fix the box held jsonEncode(log.toJson()), which has no
      // status, so every entry looked pending and was re-uploaded on start.
      final legacy = jsonEncode(log.toJson());

      final stored = StoredLog.decode(legacy);

      expect(stored.syncStatus, StoredLog.synced);
      expect(stored.transportEntries.single.mode, 'bus');
    });

    test('the status is never sent to the server', () {
      final pending = StoredLog.decode(
        StoredLog.encode(log, StoredLog.pending),
      );

      expect(pending.toSupabaseJson().containsKey('sync_status'), isFalse);
    });
  });
}
