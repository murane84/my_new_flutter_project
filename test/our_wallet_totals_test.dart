// Our Wallet Diary: the pot's arithmetic (lib/services/our_wallet_service.dart).
import 'package:aluta/services/our_wallet_service.dart';
import 'package:flutter_test/flutter_test.dart';

const alice = 1, bob = 2;

WalletEntry entry(int id, WalletPurpose p, int tzs,
    {int author = alice,
    int? member,
    int? corrects,
    String confirm = 'none',
    bool voided = false,
    bool locked = false}) {
  final e = WalletEntry.fromJson({
    'id': id,
    'author_id': author,
    'payload': '🔒s1.x$id',
    'corrects': corrects,
    'tagged_user_id': member,
    'confirm': confirm,
    'created_at': '2026-12-06T10:00:00Z',
  });
  if (!locked) {
    e.data = {
      'p': p.name,
      'amt': tzs * 100,
      'm': ?member,
      if (voided) 'void': true,
    };
  }
  return e;
}

void main() {
  test('contributions and money in fill the pot; expenses empty it', () {
    final t = WalletTotals.of([
      entry(1, WalletPurpose.contribution, 50000, member: alice),
      entry(2, WalletPurpose.contribution, 30000, member: bob),
      entry(3, WalletPurpose.income, 20000),
      entry(4, WalletPurpose.expense, 15000),
    ]);
    expect(t.cash, 85000 * 100);
    expect(t.collected, 100000 * 100);
    expect(t.spent, 15000 * 100);
    expect(t.contributed, {alice: 50000 * 100, bob: 30000 * 100});
  });

  test('paid from own pocket: spent, not out of the pot; the pot owes them', () {
    final t = WalletTotals.of([
      entry(1, WalletPurpose.contribution, 10000, member: alice),
      entry(2, WalletPurpose.advance, 4000, member: bob),
      entry(3, WalletPurpose.refund, 1500, member: bob),
    ]);
    expect(t.cash, (10000 - 1500) * 100);
    expect(t.spent, 4000 * 100);
    expect(t.potOwes, {bob: 2500 * 100});
  });

  test('a loan counts only once its member confirms; repaying clears it', () {
    final waiting = WalletTotals.of([
      entry(1, WalletPurpose.contribution, 10000, member: alice),
      entry(2, WalletPurpose.loan, 3000, member: bob, confirm: 'waiting'),
    ]);
    expect(waiting.cash, 10000 * 100);
    expect(waiting.owesPot, isEmpty);

    final ok = WalletTotals.of([
      entry(1, WalletPurpose.contribution, 10000, member: alice),
      entry(2, WalletPurpose.loan, 3000, member: bob, confirm: 'ok'),
      entry(3, WalletPurpose.repayment, 1000, member: bob),
    ]);
    expect(ok.cash, (10000 - 3000 + 1000) * 100);
    expect(ok.owesPot, {bob: 2000 * 100});

    final refused = WalletTotals.of([
      entry(2, WalletPurpose.loan, 3000, member: bob, confirm: 'no'),
    ]);
    expect(refused.cash, 0);
  });

  test('a correction replaces the entry; a cancellation removes it', () {
    final corrected = WalletTotals.of([
      entry(1, WalletPurpose.expense, 5000),
      entry(2, WalletPurpose.expense, 4500, corrects: 1),
    ]);
    expect(corrected.spent, 4500 * 100);
    expect(WalletTotals.effective([
      entry(1, WalletPurpose.expense, 5000),
      entry(2, WalletPurpose.expense, 4500, corrects: 1),
    ]).map((e) => e.id), [2]);

    final cancelled = WalletTotals.of([
      entry(1, WalletPurpose.expense, 5000),
      entry(2, WalletPurpose.expense, 5000, corrects: 1, voided: true),
    ]);
    expect(cancelled.spent, 0);
    expect(cancelled.cash, 0);
  });

  test('entries this device cannot open yet are counted as locked, not as money', () {
    final t = WalletTotals.of([
      entry(1, WalletPurpose.contribution, 10000, member: alice),
      entry(2, WalletPurpose.contribution, 99999, member: bob, locked: true),
    ]);
    expect(t.cash, 10000 * 100);
    expect(t.locked, 1);
  });
}
