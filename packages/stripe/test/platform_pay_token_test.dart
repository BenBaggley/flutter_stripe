import 'package:flutter_stripe/flutter_stripe.dart';
import 'package:flutter_test/flutter_test.dart';

// Obviously fake values: nothing here is a real key, token or card.
const _fakeKey = 'pk_test_fake_not_a_real_key';

final _fakeToken = PlatformPayToken.fromJson({
  'token': {
    'id': 'tok_fake_not_a_real_token',
    'created': '1700000000000',
    'type': 'Card',
    'livemode': false,
    'card': {'brand': 'Visa', 'last4': '0000'},
  },
});

const _params = PlatformPayPaymentMethodParams.applePay(
  applePayParams: ApplePayParams(
    merchantCountryCode: 'GB',
    currencyCode: 'GBP',
    cartItems: [
      ApplePayCartSummaryItem.immediate(label: 'Total', amount: '1.00'),
    ],
  ),
);

void main() {
  late _FakePlatform platform;

  setUpAll(() {
    platform = _FakePlatform();
    StripePlatform.instance = platform;
    Stripe.publishableKey = _fakeKey;
  });

  setUp(() => platform.calls.clear());

  test(
    'createPlatformPayToken applies settings, then creates the token',
    () async {
      final result = await Stripe.instance.createPlatformPayToken(
        params: _params,
      );

      expect(result, _fakeToken);
      expect(platform.calls, ['initialise', 'platformPayCreateToken']);
      expect(platform.lastParams, _params);
    },
  );

  test('createPlatformPayToken passes a StripeException through', () async {
    platform.createTokenError = const StripeException(
      error: LocalizedErrorMessage(code: FailureCode.Canceled),
    );
    addTearDown(() => platform.createTokenError = null);

    await expectLater(
      Stripe.instance.createPlatformPayToken(params: _params),
      throwsA(
        isA<StripeException>().having(
          (e) => e.error.code,
          'code',
          FailureCode.Canceled,
        ),
      ),
    );
  });

  for (final success in [true, false]) {
    test('completePlatformPay forwards success=$success', () async {
      final result = await Stripe.instance.completePlatformPay(
        success: success,
      );

      expect(result, isTrue);
      expect(platform.calls, ['completePlatformPay']);
      expect(platform.lastSuccess, success);
    });
  }

  for (final dismissed in [true, false]) {
    test('dismissPlatformPay returns $dismissed from the platform', () async {
      platform.dismissResult = dismissed;
      addTearDown(() => platform.dismissResult = true);

      expect(await Stripe.instance.dismissPlatformPay(), dismissed);
      expect(platform.calls, ['dismissPlatformPay']);
    });
  }
}

class _FakePlatform extends StripePlatform {
  final calls = <String>[];
  PlatformPayPaymentMethodParams? lastParams;
  bool? lastSuccess;
  StripeException? createTokenError;
  bool dismissResult = true;

  @override
  Future<void> initialise({
    required String publishableKey,
    String? stripeAccountId,
    ThreeDSecureConfigurationParams? threeDSecureParams,
    String? merchantIdentifier,
    String? urlScheme,
    bool? setReturnUrlSchemeOnAndroid,
  }) async {
    calls.add('initialise');
  }

  @override
  Future<PlatformPayToken> platformPayCreateToken({
    required PlatformPayPaymentMethodParams params,
  }) async {
    calls.add('platformPayCreateToken');
    lastParams = params;
    final error = createTokenError;
    if (error != null) throw error;
    return _fakeToken;
  }

  @override
  Future<bool> completePlatformPay({required bool success}) async {
    calls.add('completePlatformPay');
    lastSuccess = success;
    return true;
  }

  @override
  Future<bool> dismissPlatformPay() async {
    calls.add('dismissPlatformPay');
    return dismissResult;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
