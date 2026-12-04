import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stripe_platform_interface/src/method_channel_stripe.dart';
import 'package:stripe_platform_interface/stripe_platform_interface.dart';

import 'method_channel_mock.dart';

// Obviously fake values: nothing here is a real token or card.
const _fakeTokenId = 'tok_fake_not_a_real_token';

Map<String, dynamic> _fakeTokenJson() => {
  'id': _fakeTokenId,
  'created': '1700000000000',
  'type': 'Card',
  'livemode': false,
  'bankAccount': null,
  'card': {
    'id': 'card_fake_not_a_real_card',
    'brand': 'Visa',
    'last4': '0000',
    'expMonth': 1,
    'expYear': 2099,
  },
};

Map<String, dynamic> _fakeShippingContactJson() => {
  'emailAddress': 'fake@example.invalid',
  'name': {'givenName': 'Fake', 'familyName': 'Person'},
  'postalAddress': {'city': 'Faketown', 'postalCode': 'ZZ0 0ZZ'},
  'phoneNumber': null,
};

const _applePayParams = PlatformPayPaymentMethodParams.applePay(
  applePayParams: ApplePayParams(
    merchantCountryCode: 'GB',
    currencyCode: 'GBP',
    cartItems: [
      ApplePayCartSummaryItem.immediate(label: 'Total', amount: '1.00'),
    ],
  ),
);

const _googlePayParams = PlatformPayPaymentMethodParams.googlePay(
  googlePayParams: GooglePayParams(
    merchantCountryCode: 'GB',
    currencyCode: 'GBP',
    testEnv: true,
  ),
  googlePayPaymentMethodParams: GooglePayPaymentMethodParams(amount: 100),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channelName = 'flutter.stripe/payments';

  group('PlatformPayToken', () {
    test('parses the native token result', () {
      final result = PlatformPayToken.fromJson({'token': _fakeTokenJson()});

      expect(result.token.id, _fakeTokenId);
      expect(result.token.type, TokenType.Card);
      expect(result.token.livemode, isFalse);
      expect(result.token.created, '1700000000000');
      expect(result.token.card?.brand, 'Visa');
      expect(result.token.card?.last4, '0000');
      expect(result.shippingContact, isNull);
    });

    test('parses the shipping contact when present', () {
      final result = PlatformPayToken.fromJson({
        'token': _fakeTokenJson(),
        'shippingContact': _fakeShippingContactJson(),
      });

      expect(result.shippingContact?.name.givenName, 'Fake');
      expect(result.shippingContact?.postalAddress.postalCode, 'ZZ0 0ZZ');
    });

    test('parses a Google Pay contact without a shipping address', () {
      // Shape sent by Android when only the email and the billing name and
      // phone were requested: every postal field is null, street is empty.
      final result = PlatformPayToken.fromJson({
        'token': _fakeTokenJson(),
        'shippingContact': {
          'emailAddress': 'fake@example.invalid',
          'name': {'givenName': 'Fake Person'},
          'phoneNumber': '+440000000000',
          'postalAddress': {
            'city': null,
            'country': null,
            'postalCode': null,
            'state': null,
            'street': '',
            'isoCountryCode': null,
          },
        },
      });

      final contact = result.shippingContact!;
      expect(contact.emailAddress, 'fake@example.invalid');
      expect(contact.phoneNumber, '+440000000000');
      expect(contact.name.givenName, 'Fake Person');
      expect(contact.postalAddress.city, isNull);
      expect(contact.postalAddress.street, '');
    });

    test('throws when the result has no token', () {
      expect(
        () => PlatformPayToken.fromJson({'paymentMethod': <String, dynamic>{}}),
        throwsA(isA<TypeError>()),
      );
    });

    test('toString never contains the token or the shipping contact', () {
      final result = PlatformPayToken.fromJson({
        'token': _fakeTokenJson(),
        'shippingContact': _fakeShippingContactJson(),
      });

      final text = result.toString();

      expect(text, isNot(contains(_fakeTokenId)));
      expect(text, isNot(contains('0000')));
      expect(text, isNot(contains('fake@example.invalid')));
      expect(
        text,
        'PlatformPayToken(token: <redacted>, shippingContact: <redacted>)',
      );
    });
  });

  group('platformPayCreateToken', () {
    test(
      'Apple Pay: asks native for a token and a manually completed sheet',
      () async {
        final mock = MethodChannelMock(
          channelName: channelName,
          method: 'createPlatformPayPaymentMethod',
          result: {
            'token': _fakeTokenJson(),
            'shippingContact': _fakeShippingContactJson(),
          },
        );
        final sut = MethodChannelStripe(
          platformIsIos: true,
          platformIsAndroid: false,
          methodChannel: mock.methodChannel,
        );

        final result = await sut.platformPayCreateToken(
          params: _applePayParams,
        );

        expect(result.token.id, _fakeTokenId);
        expect(result.shippingContact?.name.familyName, 'Person');
        final arguments = mock.log.single.arguments as Map;
        expect(arguments['usesDeprecatedTokenFlow'], isTrue);
        expect(arguments['completesManually'], isTrue);
        final applePay = (arguments['params'] as Map)['applePay'] as Map;
        expect(applePay['usesDeprecatedTokenFlow'], isTrue);
        expect(applePay['currencyCode'], 'GBP');
        expect(applePay['merchantCountryCode'], 'GB');
        expect((arguments['params'] as Map).containsKey('googlePay'), isFalse);
      },
    );

    test('Google Pay: asks native for a token', () async {
      final mock = MethodChannelMock(
        channelName: channelName,
        method: 'createPlatformPayPaymentMethod',
        result: {'token': _fakeTokenJson()},
      );
      final sut = MethodChannelStripe(
        platformIsIos: false,
        platformIsAndroid: true,
        methodChannel: mock.methodChannel,
      );

      final result = await sut.platformPayCreateToken(params: _googlePayParams);

      expect(result.token.id, _fakeTokenId);
      expect(result.shippingContact, isNull);
      final arguments = mock.log.single.arguments as Map;
      expect(arguments['usesDeprecatedTokenFlow'], isTrue);
      final googlePay = (arguments['params'] as Map)['googlePay'] as Map;
      expect(googlePay['usesDeprecatedTokenFlow'], isTrue);
      expect(googlePay['amount'], 100);
      expect(googlePay['currencyCode'], 'GBP');
      expect(googlePay['testEnv'], isTrue);
      expect(googlePay['totalPriceStatus'], 'FINAL');
    });

    for (final (status, wire) in [
      (GooglePayTotalPriceStatus.FINAL, 'FINAL'),
      (GooglePayTotalPriceStatus.ESTIMATED, 'ESTIMATED'),
      (GooglePayTotalPriceStatus.NOT_CURRENTLY_KNOWN, 'NOT_CURRENTLY_KNOWN'),
    ]) {
      test('Google Pay: sends totalPriceStatus $wire', () async {
        final mock = MethodChannelMock(
          channelName: channelName,
          method: 'createPlatformPayPaymentMethod',
          result: {'token': _fakeTokenJson()},
        );
        final sut = MethodChannelStripe(
          platformIsIos: false,
          platformIsAndroid: true,
          methodChannel: mock.methodChannel,
        );

        await sut.platformPayCreateToken(
          params: PlatformPayPaymentMethodParams.googlePay(
            googlePayParams: const GooglePayParams(
              merchantCountryCode: 'GB',
              currencyCode: 'GBP',
            ),
            googlePayPaymentMethodParams: GooglePayPaymentMethodParams(
              amount: 100,
              totalPriceStatus: status,
            ),
          ),
        );

        final arguments = mock.log.single.arguments as Map;
        final googlePay = (arguments['params'] as Map)['googlePay'] as Map;
        expect(googlePay['totalPriceStatus'], wire);
      });
    }

    test(
      'Google Pay: payment method mode also sends totalPriceStatus',
      () async {
        final mock = MethodChannelMock(
          channelName: channelName,
          method: 'createPlatformPayPaymentMethod',
          result: {'paymentMethod': <String, dynamic>{}},
        );
        final sut = MethodChannelStripe(
          platformIsIos: false,
          platformIsAndroid: true,
          methodChannel: mock.methodChannel,
        );

        try {
          await sut.platformPayCreatePaymentMethod(params: _googlePayParams);
        } on Object {
          // Parsing the empty fake payment method is not under test here.
        }

        final arguments = mock.log.single.arguments as Map;
        final googlePay = (arguments['params'] as Map)['googlePay'] as Map;
        expect(googlePay['totalPriceStatus'], 'FINAL');
      },
    );

    test('GooglePayPaymentMethodParams round-trips totalPriceStatus', () {
      const params = GooglePayPaymentMethodParams(
        amount: 100,
        totalPriceStatus: GooglePayTotalPriceStatus.ESTIMATED,
      );

      expect(params.toJson()['totalPriceStatus'], 'ESTIMATED');
      expect(GooglePayPaymentMethodParams.fromJson(params.toJson()), params);
      expect(
        GooglePayPaymentMethodParams.fromJson({'amount': 100}).totalPriceStatus,
        GooglePayTotalPriceStatus.FINAL,
      );
    });

    test('throws a StripeException when the user cancels', () async {
      final sut = MethodChannelStripe(
        platformIsIos: true,
        platformIsAndroid: false,
        methodChannel: MethodChannelMock(
          channelName: channelName,
          method: 'createPlatformPayPaymentMethod',
          result: {
            'error': {
              'code': 'Canceled',
              'message': 'The payment has been canceled',
              'localizedMessage': 'The payment has been canceled',
            },
          },
        ).methodChannel,
      );

      await expectLater(
        sut.platformPayCreateToken(params: _applePayParams),
        throwsA(
          isA<StripeException>().having(
            (e) => e.error.code,
            'code',
            FailureCode.Canceled,
          ),
        ),
      );
    });

    test('throws a StripeException when token creation fails', () async {
      final sut = MethodChannelStripe(
        platformIsIos: false,
        platformIsAndroid: true,
        methodChannel: MethodChannelMock(
          channelName: channelName,
          method: 'createPlatformPayPaymentMethod',
          result: {
            'error': {'code': 'Failed', 'message': 'Google Pay failed.'},
          },
        ).methodChannel,
      );

      await expectLater(
        sut.platformPayCreateToken(params: _googlePayParams),
        throwsA(
          isA<StripeException>().having(
            (e) => e.error.code,
            'code',
            FailureCode.Failed,
          ),
        ),
      );
    });
  });

  group('completePlatformPay', () {
    for (final success in [true, false]) {
      test('iOS: reports success=$success to the waiting sheet', () async {
        final mock = MethodChannelMock(
          channelName: channelName,
          method: 'completePlatformPay',
          result: true,
        );
        final sut = MethodChannelStripe(
          platformIsIos: true,
          platformIsAndroid: false,
          methodChannel: mock.methodChannel,
        );

        final result = await sut.completePlatformPay(success: success);

        expect(result, isTrue);
        expect(mock.log.single.method, 'completePlatformPay');
        expect(mock.log.single.arguments, {'success': success});
      });
    }

    test('iOS: returns false when no sheet is waiting', () async {
      final sut = MethodChannelStripe(
        platformIsIos: true,
        platformIsAndroid: false,
        methodChannel: MethodChannelMock(
          channelName: channelName,
          method: 'completePlatformPay',
          result: false,
        ).methodChannel,
      );

      expect(await sut.completePlatformPay(success: true), isFalse);
    });

    test('Android: returns false without calling native', () async {
      final mock = MethodChannelMock(
        channelName: channelName,
        method: 'completePlatformPay',
        result: true,
      );
      final sut = MethodChannelStripe(
        platformIsIos: false,
        platformIsAndroid: true,
        methodChannel: mock.methodChannel,
      );

      expect(await sut.completePlatformPay(success: true), isFalse);
      expect(mock.log, isEmpty);
    });
  });

  group('dismissPlatformPay', () {
    for (final dismissed in [true, false]) {
      test('iOS: returns $dismissed from native', () async {
        final mock = MethodChannelMock(
          channelName: channelName,
          method: 'dismissPlatformPay',
          result: dismissed,
        );
        final sut = MethodChannelStripe(
          platformIsIos: true,
          platformIsAndroid: false,
          methodChannel: mock.methodChannel,
        );

        expect(await sut.dismissPlatformPay(), dismissed);
        expect(mock.log.single.method, 'dismissPlatformPay');
        expect(mock.log.single.arguments, isNull);
      });
    }

    test('iOS: treats a null result as not dismissed', () async {
      final sut = MethodChannelStripe(
        platformIsIos: true,
        platformIsAndroid: false,
        methodChannel: MethodChannelMock(
          channelName: channelName,
          method: 'dismissPlatformPay',
        ).methodChannel,
      );

      expect(await sut.dismissPlatformPay(), isFalse);
    });

    test('Android: returns false without calling native', () async {
      final mock = MethodChannelMock(
        channelName: channelName,
        method: 'dismissPlatformPay',
        result: true,
      );
      final sut = MethodChannelStripe(
        platformIsIos: false,
        platformIsAndroid: true,
        methodChannel: mock.methodChannel,
      );

      expect(await sut.dismissPlatformPay(), isFalse);
      expect(mock.log, isEmpty);
    });
  });

  test('the base platform interface does not implement the new calls', () {
    final platform = _BarePlatform();

    expect(
      () => platform.platformPayCreateToken(params: _applePayParams),
      throwsA(isA<UnimplementedError>()),
    );
    expect(
      () => platform.completePlatformPay(success: true),
      throwsA(isA<UnimplementedError>()),
    );
    expect(
      () => platform.dismissPlatformPay(),
      throwsA(isA<UnimplementedError>()),
    );
  });

  test('a MissingPluginException is not swallowed', () async {
    final sut = MethodChannelStripe(
      platformIsIos: true,
      platformIsAndroid: false,
      methodChannel: MethodChannelMock(
        channelName: channelName,
        method: 'someOtherMethod',
      ).methodChannel,
    );

    await expectLater(
      sut.completePlatformPay(success: true),
      throwsA(isA<MissingPluginException>()),
    );
  });
}

// Inherits the default implementations of [StripePlatform]; the abstract
// members it does not need are left to noSuchMethod.
class _BarePlatform extends StripePlatform {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
