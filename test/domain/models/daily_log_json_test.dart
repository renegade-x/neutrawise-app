import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:neutrawise/domain/models/daily_log.dart';

void main() {
  const log = DailyLog(
    userId: 'user-1',
    date: '2026-12-22',
    transportEntries: [TransportEntry(mode: 'car', distanceKm: 12)],
    foodEntries: [
      FoodEntry(
        mealSlot: 'Lunch',
        foodName: 'Chicken Biryani',
        category: 'poultry_chicken',
        servingSize: 'medium',
        grams: 350,
        offBarcode: 'pk_lunch_chicken_biryani',
      ),
    ],
    energyDeviations: ['ac_used'],
    energyConfirmed: true,
  );

  group('DailyLog JSON', () {
    test('a log saved with toSupabaseJson can be read back', () {
      // The server keeps the submitted entry keys and adds calculated values.
      final row = {
        ...log.toSupabaseJson(),
        'transport_co2': 2.76,
        'food_co2': 3.465,
        'xp_earned': 65,
      };
      (row['transport_entries'] as List).first['calculated_co2'] = 2.76;
      (row['food_entries'] as List).first['calculated_co2'] = 3.465;

      final parsed = DailyLog.fromJson(row);

      final trip = parsed.transportEntries.single;
      expect(trip.mode, 'car');
      expect(trip.distanceKm, 12);
      expect(trip.calculatedCo2, 2.76);

      final meal = parsed.foodEntries.single;
      expect(meal.mealSlot, 'Lunch');
      expect(meal.foodName, 'Chicken Biryani');
      expect(meal.servingSize, 'medium');
      expect(meal.grams, 350);
      expect(meal.offBarcode, 'pk_lunch_chicken_biryani');
      expect(meal.calculatedCo2, 3.465);
      expect(parsed.xpEarned, 65);
    });

    test('a server row with snake_case entries parses (as stored today)', () {
      final parsed = DailyLog.fromJson({
        'user_id': 'user-1',
        'date': '2026-12-22',
        'transport_entries': [
          {'mode': 'bus', 'distance_km': 5, 'calculated_co2': 0.445},
        ],
        'food_entries': [
          {
            'meal_slot': 'Dinner',
            'food_name': 'Daal',
            'category': 'legumes',
            'serving_size': 'small',
            'grams': 150,
            'calculated_co2': 0.1,
          },
        ],
      });

      expect(parsed.transportEntries.single.distanceKm, 5);
      expect(parsed.foodEntries.single.foodName, 'Daal');
      expect(parsed.foodEntries.single.mealSlot, 'Dinner');
    });

    test('legacy camelCase rows and the offline cache still parse', () {
      // Mirrors SyncManager, which stores jsonEncode(log.toJson()) in Hive.
      final cached = jsonDecode(jsonEncode(log.toJson()));
      final parsed = DailyLog.fromJson(cached as Map<String, dynamic>);

      expect(parsed.transportEntries.single.distanceKm, 12);
      expect(parsed.foodEntries.single.foodName, 'Chicken Biryani');
      expect(parsed.foodEntries.single.servingSize, 'medium');
    });
  });
}
