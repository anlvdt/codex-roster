import Foundation
import Testing
@testable import CodexRoster

@Test func parserExtractsSplitSectionVietnameseDropWithPhoneCdkAndSpecialPasswords() {
    let secret1 = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    let secret2 = "JBSWY3DPEHPK3PXPJBSWY3DPEHPK3PXP"
    let secret3 = "KRSXG5CTMVRXEZLUORSXG5CTMVRXEZLU"
    let raw = """
    📋 THÔNG TIN TÀI KHOẢN:

    ━━━ Tài khoản 1 ━━━
    🔗 Link:

    https://phone.cdkfast.com/cdk/TESTCODE1

    ━━━ Tài khoản 2 ━━━
    🔗 Link:

    https://phone.cdkfast.com/cdk/TESTCODE2

    ━━━ Tài khoản 3 ━━━
    🔗 Link:

    https://phone.cdkfast.com/cdk/TESTCODE3

    🔑 Tài khoản của bạn:
    1. user1@example.invalid|y!&fa8w@O*Jy@&%|\(secret1)
    2. user2@example.invalid|2VPuG&8NUii^iJ#l|\(secret2)
    3. user3@example.invalid|WCQV1nu2AcG4V*T*|\(secret3)
    """

    let result = BulkAccountParser.parse(raw)
    #expect(result.entries.count == 3)
    #expect(result.unmatchedPhoneLinks.isEmpty)

    #expect(result.entries[0].index == 1)
    #expect(result.entries[0].email == "user1@example.invalid")
    #expect(result.entries[0].password == "y!&fa8w@O*Jy@&%")
    #expect(result.entries[0].twoFactor == secret1)
    #expect(result.entries[0].phoneCdkURL == "https://phone.cdkfast.com/cdk/TESTCODE1")
    #expect(result.entries[0].phoneCdkCode == "TESTCODE1")
    #expect(result.entries[0].selected)

    #expect(result.entries[1].index == 2)
    #expect(result.entries[1].email == "user2@example.invalid")
    #expect(result.entries[1].password == "2VPuG&8NUii^iJ#l")
    #expect(result.entries[1].twoFactor == secret2)
    #expect(result.entries[1].phoneCdkURL == "https://phone.cdkfast.com/cdk/TESTCODE2")

    #expect(result.entries[2].index == 3)
    #expect(result.entries[2].email == "user3@example.invalid")
    #expect(result.entries[2].password == "WCQV1nu2AcG4V*T*")
    #expect(result.entries[2].twoFactor == secret3)
    #expect(result.entries[2].phoneCdkURL == "https://phone.cdkfast.com/cdk/TESTCODE3")
}

@Test func parserPairsPhoneCdkByExplicitIndexEvenWhenOutOfOrder() {
    let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    let raw = """
    ━━━ Tài khoản 2 ━━━
    🔗 Link:
    https://phone.cdkfast.com/cdk/SECOND02

    ━━━ Tài khoản 1 ━━━
    🔗 Link:
    https://phone.cdkfast.com/cdk/FIRST001

    1. alpha@example.invalid|AlphaPass!1|\(secret)
    2. beta@example.invalid|BetaPass!2|\(secret)
    """

    let result = BulkAccountParser.parse(raw)
    #expect(result.entries.count == 2)
    #expect(result.entries[0].phoneCdkURL == "https://phone.cdkfast.com/cdk/FIRST001")
    #expect(result.entries[1].phoneCdkURL == "https://phone.cdkfast.com/cdk/SECOND02")
}

@Test func parserSupportsInlineFourFieldsTwoFieldsColonAndLabeledBlocks() {
    let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    let raw = """
    inline@example.invalid|Pass#1|\(secret)|https://phone.cdkfast.com/cdk/INLINE01
    twofield@example.invalid|PassOnly123456
    colon@example.invalid:ColonPass!1:\(secret)

    Email: labeled@example.invalid
    Mật khẩu: LabeledPass*9
    2FA: https://2fa.live/tok/\(secret)
    Link: https://phone.cdkfast.com/cdk/LABELED1
    """

    let result = BulkAccountParser.parse(raw)
    #expect(result.entries.count == 4)

    #expect(result.entries[0].email == "inline@example.invalid")
    #expect(result.entries[0].phoneCdkCode == "INLINE01")
    #expect(result.entries[0].twoFactor == secret)

    #expect(result.entries[1].email == "twofield@example.invalid")
    #expect(result.entries[1].password == "PassOnly123456")
    #expect(result.entries[1].twoFactor.isEmpty)

    #expect(result.entries[2].email == "colon@example.invalid")
    #expect(result.entries[2].password == "ColonPass!1")
    #expect(result.entries[2].twoFactor == secret)

    #expect(result.entries[3].email == "labeled@example.invalid")
    #expect(result.entries[3].password == "LabeledPass*9")
    #expect(result.entries[3].twoFactor == "https://2fa.live/tok/\(secret)")
    #expect(result.entries[3].phoneCdkCode == "LABELED1")
}

@Test func parserFlagsDuplicatesAndExistingRosterAccountsAsDeselected() {
    let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    let raw = """
    1. existing@example.invalid|Pass1!|\(secret)
    2. fresh@example.invalid|Pass2!|\(secret)
    3. FRESH@example.invalid|Pass3!|\(secret)
    """

    let result = BulkAccountParser.parse(raw, existingEmails: ["EXISTING@example.invalid"])
    #expect(result.entries.count == 3)

    #expect(result.entries[0].alreadyInRoster)
    #expect(!result.entries[0].duplicateInBatch)
    #expect(!result.entries[0].selected)

    #expect(!result.entries[1].alreadyInRoster)
    #expect(!result.entries[1].duplicateInBatch)
    #expect(result.entries[1].selected)

    #expect(!result.entries[2].alreadyInRoster)
    #expect(result.entries[2].duplicateInBatch)
    #expect(!result.entries[2].selected)
}

@Test func parserRejectsUnsafePhoneCdkSchemesAndSupportsSingleLineShortcut() {
    let secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
    let unsafe = OpenAILoginCredentials(
        email: "user@example.invalid",
        password: "pw",
        twoFactor: "",
        phoneCdkURL: "javascript:alert(1)"
    )
    #expect(unsafe.validatedPhoneCdkURL == nil)
    #expect(unsafe.phoneCdkParseError != nil)
    #expect(!unsafe.isReadyToStart)

    let shortcut = BulkAccountParser.parseSingleLineShortcut(
        "quick@example.invalid|QuickPass!|\(secret)|https://phone.cdkfast.com/cdk/QUICK999"
    )
    #expect(shortcut?.email == "quick@example.invalid")
    #expect(shortcut?.password == "QuickPass!")
    #expect(shortcut?.twoFactor == secret)
    #expect(shortcut?.phoneCdkCode == "QUICK999")
}
