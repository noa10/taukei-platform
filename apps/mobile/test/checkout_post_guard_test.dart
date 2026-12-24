import 'package:flutter_test/flutter_test.dart';
import 'package:tauke_merchant/checkout.dart';
import 'package:tauke_merchant/register.dart';

import 'register_test.dart' show FakeApi, FakeJournal, sampleReceipt;

void main() {
  test(
    'a malformed POST and failed conflict write cannot turn Paid on restart',
    () async {
      final journal = FakeJournal();
      final api = FakeApi(Installation.a)
        ..onPost = (_) {
          journal.failNextReplace = true;
        }
        ..postResults.add(sampleReceipt(totalSen: 1400));
      final first = Register(api, journal);
      await first.open();
      await first.signIn('test');
      first.selectShift();
      await first.prepare();
      await first.collect();
      expect(api.posts, hasLength(1));
      expect(first.view, TillView.blocked);
      first.dispose();
      final coldApi = FakeApi(Installation.a)
        ..lookupResults.add(sampleReceipt());
      final cold = Register(
        coldApi,
        FakeJournal(RecordSlot.decode(journal.record!.encode())),
      );
      addTearDown(cold.dispose);
      await cold.open();
      await cold.signIn('test');
      expect(coldApi.posts, isEmpty);
      expect(cold.view, TillView.checking);
    },
  );
}
