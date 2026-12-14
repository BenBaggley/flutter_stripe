//
//  ApplePayViewController.swift
//  stripe-react-native
//
//  Created by Charles Cruzan on 9/15/22.
//

import Foundation
import PassKit
import Stripe

extension StripeSdkImpl: PKPaymentAuthorizationViewControllerDelegate, STPApplePayContextDelegate {
    public func paymentAuthorizationViewController(
        _ controller: PKPaymentAuthorizationViewController,
        didAuthorizePayment payment: PKPayment,
        handler completion: @escaping (PKPaymentAuthorizationResult) -> Void
    ) {
        // A sheet that has already finished must not take the resolver of the
        // sheet that replaced it.
        guard controller === applePaymentAuthorizationController else {
            completion(PKPaymentAuthorizationResult(status: .failure, errors: nil))
            return
        }
        applePaymentMethodFlowCanBeCanceled = false

        // The promise can only be resolved once. After a failure the sheet stays
        // up and the user can authorise again; that attempt fails straight away.
        guard let resolve = createPlatformPayPaymentMethodResolver else {
            completion(PKPaymentAuthorizationResult(status: .failure, errors: nil))
            return
        }
        createPlatformPayPaymentMethodResolver = nil
        let completesManually = platformPayCompletesManually

        // The sheet can finish (closed, timed out by PassKit or dismissed through
        // `dismissPlatformPay`) while the token or payment method is still being
        // created. A result created after that must not reach the caller.
        let sheetHasFinished: () -> Bool = { [weak self] in
            self?.applePaymentAuthorizationController !== controller
        }
        let resolveSheetFinished: () -> Void = {
            resolve(Errors.createError(ErrorType.Canceled, "The payment has been canceled"))
            completion(PKPaymentAuthorizationResult(status: .failure, errors: nil))
        }
        // When the token or payment method can't be created the sheet must show
        // a failure, not a success.
        let fail: (NSDictionary) -> Void = { errorResult in
            if sheetHasFinished() {
                resolveSheetFinished()
                return
            }
            resolve(errorResult)
            completion(PKPaymentAuthorizationResult(status: .failure, errors: nil))
        }
        // With `completesManually` the sheet stays open until the caller has
        // charged the token and reports the result through `completePlatformPay`.
        let succeed: (NSDictionary) -> Void = { promiseResult in
            if sheetHasFinished() {
                resolveSheetFinished()
                return
            }
            if completesManually {
                self.pendingPlatformPayCompletion = completion
                resolve(promiseResult)
            } else {
                resolve(promiseResult)
                completion(PKPaymentAuthorizationResult(status: .success, errors: nil))
            }
        }

        if platformPayUsesDeprecatedTokenFlow {
            STPAPIClient.shared.createToken(with: payment) { token, error in
                if let error = error {
                    fail(Errors.createError(ErrorType.Failed, error))
                } else if let token = token {
                    var promiseResult: [String: Any] = [
                        "token": Mappers.mapFromToken(token: token.splitApplePayAddressByNewline()),
                    ]
                    if let shippingContact = payment.shippingContact {
                        promiseResult["shippingContact"] = Mappers.mapFromShippingContact(shippingContact: shippingContact)
                    }
                    succeed(promiseResult as NSDictionary)
                } else {
                    fail(Errors.createError(ErrorType.Failed, "Apple Pay returned no token."))
                }
            }
        } else {
            STPAPIClient.shared.createPaymentMethod(with: payment) { paymentMethod, error in
                if let error = error {
                    fail(Errors.createError(ErrorType.Failed, error))
                } else if let paymentMethod = Mappers.mapFromPaymentMethod(paymentMethod?.splitApplePayAddressByNewline()) {
                    var promiseResult: [String: Any] = [
                        "paymentMethod": paymentMethod,
                    ]
                    if let shippingContact = payment.shippingContact {
                        promiseResult["shippingContact"] = Mappers.mapFromShippingContact(shippingContact: shippingContact)
                    }
                    succeed(promiseResult as NSDictionary)
                } else {
                    fail(Errors.createError(ErrorType.Failed, "Apple Pay returned no payment method."))
                }
            }
        }
    }

    public func paymentAuthorizationViewControllerDidFinish(
        _ controller: PKPaymentAuthorizationViewController
    ) {
        // Always dismiss the sheet that finished, also when `dismissPlatformPay`
        // has already released it: its dismiss does nothing while the sheet is
        // still being presented.
        controller.dismiss(animated: true)
        // A late call from an earlier sheet must not touch the current one.
        if applePaymentAuthorizationController == nil || applePaymentAuthorizationController === controller {
            releaseApplePaySheet()
        }
    }

    func maybeDismissApplePay() -> Bool {
        let controller = applePaymentAuthorizationController
        releaseApplePaySheet()
        guard let controller = controller else {
            return false
        }
        DispatchQueue.main.async {
            controller.dismiss(animated: true)
        }
        return true
    }

    private func releaseApplePaySheet() {
        // The sheet is going away (closed, timed out by PassKit or dismissed),
        // so a later `completePlatformPay` has nothing to complete, a call still
        // waiting for the user is canceled, and a token or payment method still
        // being created is dropped (see `sheetHasFinished`).
        pendingPlatformPayCompletion = nil
        if let resolve = createPlatformPayPaymentMethodResolver {
            createPlatformPayPaymentMethodResolver = nil
            resolve(Errors.createError(ErrorType.Canceled, "The payment has been canceled"))
        }
        applePaymentMethodFlowCanBeCanceled = false
        applePaymentAuthorizationController = nil
    }

    @available(iOS 15.0, *)
    public func paymentAuthorizationViewController(
        _ controller: PKPaymentAuthorizationViewController,
        didChangeCouponCode couponCode: String,
        handler completion: @escaping (PKPaymentRequestCouponCodeUpdate) -> Void
    ) {
        if let callback = self.couponCodeEnteredJSCallback {
            self.couponCodeUpdateCompletion = completion
            callback(["couponCode": couponCode])
        } else {
            completion(
                PKPaymentRequestCouponCodeUpdate.init(
                    errors: self.applePayCouponCodeErrors,
                    paymentSummaryItems: self.applePaySummaryItems,
                    shippingMethods: self.applePayShippingMethods
                )
            )
        }
    }

    public func paymentAuthorizationViewController(
        _ controller: PKPaymentAuthorizationViewController,
        didSelect shippingMethod: PKShippingMethod,
        handler completion: @escaping (PKPaymentRequestShippingMethodUpdate) -> Void
    ) {
        if let callback = self.shippingMethodUpdateJSCallback {
            self.shippingMethodUpdateCompletion = completion
            callback(["shippingMethod": Mappers.mapFromShippingMethod(shippingMethod: shippingMethod)])
        } else {
            completion(
                PKPaymentRequestShippingMethodUpdate.init(paymentSummaryItems: applePaySummaryItems)
            )
        }
    }

    public func paymentAuthorizationViewController(
        _ controller: PKPaymentAuthorizationViewController,
        didSelectShippingContact contact: PKContact,
        handler completion: @escaping (PKPaymentRequestShippingContactUpdate) -> Void
    ) {
        if let callback = self.shippingContactUpdateJSCallback {
            self.shippingContactUpdateCompletion = completion
            callback(["shippingContact": Mappers.mapFromShippingContact(shippingContact: contact)])
        } else {
            completion(
                PKPaymentRequestShippingContactUpdate.init(
                    errors: applePayShippingAddressErrors,
                    paymentSummaryItems: applePaySummaryItems,
                    shippingMethods: applePayShippingMethods
                )
            )
        }
    }

    public func applePayContext(
        _ context: STPApplePayContext,
        didSelect shippingMethod: PKShippingMethod,
        handler: @escaping (PKPaymentRequestShippingMethodUpdate) -> Void
    ) {
        if let callback = self.shippingMethodUpdateJSCallback {
            self.shippingMethodUpdateCompletion = handler
            callback(["shippingMethod": Mappers.mapFromShippingMethod(shippingMethod: shippingMethod)])
        } else {
            handler(
                PKPaymentRequestShippingMethodUpdate.init(paymentSummaryItems: applePaySummaryItems)
            )
        }
    }

    public func applePayContext(
        _ context: STPApplePayContext,
        didSelectShippingContact contact: PKContact,
        handler: @escaping (PKPaymentRequestShippingContactUpdate) -> Void
    ) {
        if let callback = self.shippingContactUpdateJSCallback {
            self.shippingContactUpdateCompletion = handler
            callback(["shippingContact": Mappers.mapFromShippingContact(shippingContact: contact)])
        } else {
            handler(
                PKPaymentRequestShippingContactUpdate.init(
                    errors: applePayShippingAddressErrors,
                    paymentSummaryItems: applePaySummaryItems,
                    shippingMethods: applePayShippingMethods
                )
            )
        }
    }

    public func applePayContext(
        _ context: STPApplePayContext,
        didCreatePaymentMethod paymentMethod: STPPaymentMethod,
        paymentInformation: PKPayment,
        completion: @escaping STPIntentClientSecretCompletionBlock
    ) {
        self.confirmApplePayPaymentMethod = paymentMethod
        if let clientSecret = self.confirmApplePayPaymentClientSecret {
            completion(clientSecret, nil)
        } else if let clientSecret = self.confirmApplePaySetupClientSecret {
            completion(clientSecret, nil)
        } else {
            RCTMakeAndLogError("Tried to complete Apple Pay payment, but no client secret was found.", nil, nil)
        }
    }

    public func applePayContext(
        _ context: STPApplePayContext,
        willCompleteWithResult authorizationResult: PKPaymentAuthorizationResult,
        handler: @escaping (PKPaymentAuthorizationResult) -> Void
    ) {
        if let callback = self.platformPayOrderTrackingJSCallback {
            self.orderTrackingHandler = (authorizationResult, handler)
            callback(nil)
        } else {
            handler(authorizationResult)
        }
    }

    public func applePayContext(
        _ context: STPApplePayContext,
        didCompleteWith status: STPPaymentStatus,
        error: Error?
    ) {
        switch status {
        case .success:
            if let resolve = self.confirmApplePayResolver {
                if let clientSecret = self.confirmApplePayPaymentClientSecret {
                    STPAPIClient.shared.retrievePaymentIntent(withClientSecret: clientSecret) { (paymentIntent, error) in
                        guard error == nil else {
                            if let lastPaymentError = paymentIntent?.lastPaymentError {
                                resolve(Errors.createError(ErrorType.Unknown, lastPaymentError))
                            } else {
                                resolve(Errors.createError(ErrorType.Unknown, error as NSError?))
                            }
                            return
                        }

                        if let paymentIntent = paymentIntent {
                            let result = Mappers.mapFromPaymentIntent(paymentIntent: paymentIntent)
                            if paymentIntent.paymentMethod == nil {
                                result.setValue(Mappers.mapFromPaymentMethod(self.confirmApplePayPaymentMethod), forKey: "paymentMethod")
                            }
                            resolve(Mappers.createResult("paymentIntent", result))
                        } else {
                            resolve(Mappers.createResult("paymentIntent", nil))
                        }
                        self.confirmApplePayPaymentMethod = nil
                    }
                } else if let clientSecret = self.confirmApplePaySetupClientSecret {
                    STPAPIClient.shared.retrieveSetupIntent(withClientSecret: clientSecret) { (setupIntent, error) in
                        guard error == nil else {
                            if let lastSetupError = setupIntent?.lastSetupError {
                                resolve(Errors.createError(ErrorType.Unknown, lastSetupError))
                            } else {
                                resolve(Errors.createError(ErrorType.Unknown, error?.localizedDescription))
                            }
                            return
                        }

                        if let setupIntent = setupIntent {
                            let result = Mappers.mapFromSetupIntent(setupIntent: setupIntent)
                            if setupIntent.paymentMethod == nil {
                                result.setValue(Mappers.mapFromPaymentMethod(self.confirmApplePayPaymentMethod), forKey: "paymentMethod")
                            }
                            resolve(Mappers.createResult("setupIntent", result))
                        } else {
                            resolve(Mappers.createResult("setupIntent", nil))
                        }
                        self.confirmApplePayPaymentMethod = nil
                    }
                }
            }
        case .error:
            if let resolve = self.confirmApplePayResolver {
                resolve(Errors.createError(ErrorType.Failed, error as NSError?))
            }
        case .userCancellation:
            let message = "The payment has been canceled"
            if let resolve = self.confirmApplePayResolver {
                resolve(Errors.createError(ErrorType.Canceled, message))
            }
        @unknown default:
            if let resolve = self.confirmApplePayResolver {
                resolve(Errors.createError(ErrorType.Unknown, error as NSError?))
            }
        }
        confirmApplePayResolver = nil
        confirmApplePayPaymentClientSecret = nil
        confirmApplePaySetupClientSecret = nil
    }

}

extension STPPaymentMethod {
    func splitApplePayAddressByNewline() -> STPPaymentMethod {
        let address = self.billingDetails?.address?.line1?.split(whereSeparator: \.isNewline)
        if address?.indices.contains(0) == true {
            self.billingDetails?.address?.line1 = String(address?[0] ?? "")
        }
        if address?.indices.contains(1) == true {
            self.billingDetails?.address?.line2 = String(address?[1] ?? "")
        }
        return self
    }
}

extension STPToken {
    func splitApplePayAddressByNewline() -> STPToken {
        let address = self.card?.address?.line1?.split(whereSeparator: \.isNewline)
        if address?.indices.contains(0) == true {
            self.card?.address?.line1 = String(address?[0] ?? "")
        }
        if address?.indices.contains(1) == true {
            self.card?.address?.line2 = String(address?[1] ?? "")
        }
        return self
    }
}
