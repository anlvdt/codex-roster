import Foundation
import Testing
@testable import CodexRoster

@Test func forceSwitchOrderedStepsDocumentSaveBeforeDesktopQuit() {
    // Regression for session longevity: macOS must persist live auth.json into
    // the roster before ChatGPTDesktop.prepareForAccountSwitch can escalate to
    // SIGKILL (which otherwise freezes a stale already-consumed refresh token).
    #expect(AccountActivationSafety.forceSwitchOrderedSteps == [
        "preserveLiveSessionBeforeDesktopQuit",
        "prepareForAccountSwitch",
        "clearDesktopWebSessionCache",
        "activate",
        "relaunchAndConfirm",
    ])
    #expect(AccountActivationSafety.forceSwitchOrderedSteps.first == "preserveLiveSessionBeforeDesktopQuit")
    #expect(
        AccountActivationSafety.forceSwitchOrderedSteps.firstIndex(of: "preserveLiveSessionBeforeDesktopQuit")!
            < AccountActivationSafety.forceSwitchOrderedSteps.firstIndex(of: "prepareForAccountSwitch")!
    )
    #expect(
        AccountActivationSafety.forceSwitchOrderedSteps.firstIndex(of: "prepareForAccountSwitch")!
            < AccountActivationSafety.forceSwitchOrderedSteps.firstIndex(of: "clearDesktopWebSessionCache")!
    )
    #expect(
        AccountActivationSafety.forceSwitchOrderedSteps.firstIndex(of: "clearDesktopWebSessionCache")!
            < AccountActivationSafety.forceSwitchOrderedSteps.firstIndex(of: "activate")!
    )
}

@Test func missingLiveAuthErrorDetectionMatchesSaveFailureWording() {
    struct Probe: LocalizedError {
        let errorDescription: String?
    }
    #expect(AccountActivationSafety.isMissingLiveAuthError(
        Probe(errorDescription: "no live Codex auth bundle found at /tmp/.codex")
    ))
    #expect(AccountActivationSafety.isMissingLiveAuthError(
        Probe(errorDescription: "No live auth present")
    ))
    #expect(!AccountActivationSafety.isMissingLiveAuthError(
        Probe(errorDescription: "could not encrypt snapshot")
    ))
}

@Test func trustedResetSourceURLAcceptsCanonicalStatusAndSiteLinks() {
    #expect(
        trustedResetSourceURL("https://x.com/thsottiaux/status/2090964822422949999")?.absoluteString
            == "https://x.com/thsottiaux/status/2090964822422949999"
    )
    #expect(
        trustedResetSourceURL("https://codex-resets.com/")?.absoluteString
            == "https://codex-resets.com/"
    )
    #expect(
        trustedResetSourceURL("https://codex-reset.com/api/forecast")?.absoluteString
            == "https://codex-reset.com/api/forecast"
    )
    for value in [
        "https://evil.example/phish",
        "file:///etc/passwd",
        "custom-handler://open",
        "https://x.com@evil.example/thsottiaux/status/2090964822422949999",
        "https://x.com/other/status/2090964822422949999",
        "https://x.com/thsottiaux/status/not-a-tweet",
        "https://x.com/thsottiaux/status/2090964822422949999?redirect=1",
        "https://x.com/thsottiaux/status/123",
        "https://x.com/thsottiaux/status/２０９０９６４８２２４２２９４９９９",
    ] {
        #expect(trustedResetSourceURL(value) == nil)
    }
}

@Test func bankedResetSwitchRequiresPaidUsableAccountMetadata() {
    #expect(bankedResetSwitchIsAllowed(
        planLabel: "Plus",
        usageError: nil,
        availableCount: 1
    ))
    #expect(!bankedResetSwitchIsAllowed(
        planLabel: "Free",
        usageError: nil,
        availableCount: 1
    ))
    #expect(!bankedResetSwitchIsAllowed(
        planLabel: "Go",
        usageError: nil,
        availableCount: 1
    ))
    #expect(!bankedResetSwitchIsAllowed(
        planLabel: nil,
        usageError: nil,
        availableCount: 1
    ))
    #expect(!bankedResetSwitchIsAllowed(
        planLabel: "Pro",
        usageError: "local recovery required",
        availableCount: 1
    ))
    #expect(!bankedResetSwitchIsAllowed(
        planLabel: "Pro",
        usageError: "credential key could not decrypt snapshot payload",
        availableCount: 1
    ))
    #expect(!bankedResetSwitchIsAllowed(
        planLabel: "Pro",
        usageError: "token refresh failed: invalid_grant",
        availableCount: 1
    ))
    #expect(!bankedResetSwitchIsAllowed(
        planLabel: "Pro",
        usageError: nil,
        availableCount: 0
    ))
}

@Test func bankedResetTotalPrefersTallerAvailableCreditList() {
    let now = RustDate(value: Date(timeIntervalSince1970: 1_700_000_000))
    let underReported = BankedResetSummary(
        availableCount: 1,
        credits: [
            BankedResetCredit(
                id: "a",
                resetType: "codex_rate_limits",
                status: "available",
                grantedAt: now,
                expiresAt: nil,
                title: nil,
                description: nil
            ),
            BankedResetCredit(
                id: "b",
                resetType: "codex_rate_limits",
                status: "available",
                grantedAt: now,
                expiresAt: nil,
                title: nil,
                description: nil
            ),
            BankedResetCredit(
                id: "c",
                resetType: "codex_rate_limits",
                status: "redeemed",
                grantedAt: now,
                expiresAt: nil,
                title: nil,
                description: nil
            ),
        ]
    )
    #expect(underReported.totalAvailableCount == 2)

    let summaryOnly = BankedResetSummary(availableCount: 4, credits: nil)
    #expect(summaryOnly.totalAvailableCount == 4)

    let cappedList = BankedResetSummary(
        availableCount: 3,
        credits: [
            BankedResetCredit(
                id: "only",
                resetType: "codex_rate_limits",
                status: "available",
                grantedAt: now,
                expiresAt: nil,
                title: nil,
                description: nil
            )
        ]
    )
    #expect(cappedList.totalAvailableCount == 3)
}

@Test func contextMenuDeleteResolvesByCapturedAccountIDNotListIndex() {
    let first = SavedAccount(
        id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
        provider: "open_ai",
        email: "alpha@example.com",
        name: "Alpha",
        customLabel: nil,
        planLabel: "Pro",
        environment: "macos",
        isActive: false,
        archived: false,
        usage: nil,
        usageError: nil
    )
    let second = SavedAccount(
        id: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
        provider: "open_ai",
        email: "beta@example.com",
        name: "Beta",
        customLabel: nil,
        planLabel: "Pro",
        environment: "macos",
        isActive: true,
        archived: false,
        usage: nil,
        usageError: nil
    )
    let accounts = [first, second]

    // Right-click on Beta must delete Beta even if Alpha is index 0 / "selected".
    let resolved = accountForContextMenuAction(in: accounts, capturedID: second.id)
    #expect(resolved?.id == second.id)
    #expect(resolved?.email == "beta@example.com")
    #expect(accountForContextMenuAction(in: accounts, capturedID: UUID()) == nil)
}

@Test func reloginResolvesByCapturedAccountIDNotFirstRequiresLogin() {
    let firstNeedsLogin = SavedAccount(
        id: UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")!,
        provider: "open_ai",
        email: "alpha@example.com",
        name: "Alpha",
        customLabel: nil,
        planLabel: "Pro",
        environment: "macos",
        isActive: false,
        archived: false,
        usage: nil,
        usageError: "login required"
    )
    let secondNeedsLogin = SavedAccount(
        id: UUID(uuidString: "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb")!,
        provider: "open_ai",
        email: "beta@example.com",
        name: "Beta",
        customLabel: nil,
        planLabel: "Pro",
        environment: "macos",
        isActive: false,
        archived: false,
        usage: nil,
        usageError: "login required"
    )
    let accounts = [firstNeedsLogin, secondNeedsLogin]

    #expect(firstNeedsLogin.requiresLogin)
    #expect(secondNeedsLogin.requiresLogin)

    // Regression: Login on Beta must not open Alpha (first requiresLogin).
    let buggyFirst = accounts.first { !$0.archived && $0.requiresLogin }?.id
    #expect(buggyFirst == firstNeedsLogin.id)

    let resolved = accountIDForReloginNotification(in: accounts, capturedID: secondNeedsLogin.id)
    #expect(resolved == secondNeedsLogin.id)
    #expect(resolved != buggyFirst)

    // Missing / unknown captured ID must never fall back to first requiresLogin.
    #expect(accountIDForReloginNotification(in: accounts, capturedID: nil) == nil)
    #expect(accountIDForReloginNotification(in: accounts, capturedID: UUID()) == nil)
}

@Test func accountUsageDecodesSubscriptionPeriodAndLegacyCache() throws {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let current = try decoder.decode(
        AccountUsage.self,
        from: Data(#"{"subscription_active_until":[2026,268,10,31,8,0,0,0,0]}"#.utf8)
    )
    #expect(current.subscriptionActiveUntil?.value.timeIntervalSince1970 == 1_790_332_268)

    let legacy = try decoder.decode(AccountUsage.self, from: Data("{}".utf8))
    #expect(legacy.subscriptionActiveUntil == nil)
}

@Test func deferredAccessTokenUnauthorizedIsNotNeedsAction() {
    let account = SavedAccount(
        id: UUID(),
        provider: "open_ai",
        email: "deferred@example.com",
        name: nil,
        customLabel: nil,
        planLabel: "Pro",
        environment: "macos",
        isActive: false,
        archived: false,
        usage: nil,
        usageError: "Usage unavailable [access_token_unauthorized]: OpenAI rejected the current access token, but the saved refresh token was not proven invalid."
    )

    #expect(account.hasDeferredAccessTokenRefresh)
    #expect(account.triage != .needsAction)
    #expect(account.triage == .resting)
    #expect(account.usageStatus(in: .english).contains("refresh safely on the next switch"))
    #expect(account.usageStatus(in: .vietnamese).contains("làm mới an toàn khi chuyển"))
    #expect(RosterListFilter.deferredUnverified.matches(account))
    #expect(!RosterListFilter.triage(.needsAction).matches(account))
    #expect(!activationIsBlockedByUsageError(account.usageError))
    #expect(usageErrorIsDeferredAccessTokenRefresh(account.usageError))
    #expect(!usageErrorRequiresLogin(account.usageError))
}

@Test func usageErrorClassifiersMatchRustSourceOfTruth() {
    #expect(usageErrorRequiresLogin("Login required [refresh_token_rejected]: dead"))
    #expect(usageErrorRequiresLogin("token refresh failed: invalid_grant"))
    #expect(usageErrorRequiresLogin("Your session has ended"))
    #expect(!usageErrorRequiresLogin("Usage unavailable [access_token_unauthorized]: soft"))
    #expect(usageErrorRequiresLocalRecovery("Local recovery required [local_snapshot_unreadable]"))
    #expect(usageErrorRequiresLocalRecovery("credential key could not decrypt snapshot payload"))
    #expect(activationIsBlockedByUsageError("login required"))
    #expect(!activationIsBlockedByUsageError("Usage unavailable [access_token_unauthorized]: soft"))
    #expect(CodexLoginPort.primary == 1455)
    #expect(CodexLoginPort.fallback == 1457)
}

@Test func fiveHourQuotaRemainsPrimaryAndWeeklyStaysIndependent() throws {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let usage = try decoder.decode(
        AccountUsage.self,
        from: Data(#"""
        {
            "five_hour":{"remaining_percent":74,"reset_at":[2099,132,10,0,0,0,0,0,0]},
            "weekly":{"remaining_percent":22,"reset_at":[2099,136,10,0,0,0,0,0,0]}
        }
        """#.utf8)
    )
    let account = SavedAccount(
        id: UUID(),
        provider: "open_ai",
        email: "person@example.com",
        name: nil,
        customLabel: nil,
        planLabel: "Pro",
        environment: "macos",
        isActive: true,
        archived: false,
        usage: usage,
        usageError: nil
    )

    #expect(account.primaryQuotaWindow?.remainingPercent == 74)
    #expect(account.switchQuotaScore == 22_074)
    #expect(account.usageStatus(in: .vietnamese).contains("5 giờ còn 74%"))
    #expect(account.usageStatus(in: .vietnamese).contains("tuần còn 22%"))
}

@Test func weeklyQuotaSortOrdersBySwitchQuotaScoreNotUsableFirst() throws {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let highWeeklyZeroFive = try decoder.decode(
        AccountUsage.self,
        from: Data(#"""
        {
            "five_hour":{"remaining_percent":0,"reset_at":[2099,132,10,0,0,0,0,0,0]},
            "weekly":{"remaining_percent":84,"reset_at":[2099,136,10,0,0,0,0,0,0]}
        }
        """#.utf8)
    )
    let lowWeeklySomeFive = try decoder.decode(
        AccountUsage.self,
        from: Data(#"""
        {
            "five_hour":{"remaining_percent":14,"reset_at":[2099,132,10,0,0,0,0,0,0]},
            "weekly":{"remaining_percent":2,"reset_at":[2099,136,10,0,0,0,0,0,0]}
        }
        """#.utf8)
    )
    let usableUsage = try decoder.decode(
        AccountUsage.self,
        from: Data(#"""
        {
            "five_hour":{"remaining_percent":40,"reset_at":[2099,132,10,0,0,0,0,0,0]},
            "weekly":{"remaining_percent":80,"reset_at":[2099,136,10,0,0,0,0,0,0]}
        }
        """#.utf8)
    )
    let lowUsableUsage = try decoder.decode(
        AccountUsage.self,
        from: Data(#"""
        {
            "five_hour":{"remaining_percent":10,"reset_at":[2099,132,10,0,0,0,0,0,0]},
            "weekly":{"remaining_percent":50,"reset_at":[2099,136,10,0,0,0,0,0,0]}
        }
        """#.utf8)
    )
    let exhaustedUsage = try decoder.decode(
        AccountUsage.self,
        from: Data(#"""
        {
            "five_hour":{"remaining_percent":0,"reset_at":[2099,132,10,0,0,0,0,0,0]},
            "weekly":{"remaining_percent":0,"reset_at":[2099,136,10,0,0,0,0,0,0]}
        }
        """#.utf8)
    )
    let weeklyDeadUsage = try decoder.decode(
        AccountUsage.self,
        from: Data(#"""
        {
            "five_hour":{"remaining_percent":90,"reset_at":[2099,132,10,0,0,0,0,0,0]},
            "weekly":{"remaining_percent":0,"reset_at":[2099,136,10,0,0,0,0,0,0]}
        }
        """#.utf8)
    )
    func account(email: String, plan: String, usage: AccountUsage?) -> SavedAccount {
        SavedAccount(
            id: UUID(),
            provider: "open_ai",
            email: email,
            name: email,
            customLabel: nil,
            planLabel: plan,
            environment: "macos",
            isActive: false,
            archived: false,
            usage: usage,
            usageError: nil
        )
    }
    let highWeekly = account(email: "high-wk@example.com", plan: "Plus", usage: highWeeklyZeroFive)
    let lowWeekly = account(email: "low-wk@example.com", plan: "Pro", usage: lowWeeklySomeFive)
    let usable = account(email: "usable@example.com", plan: "Plus", usage: usableUsage)
    let lowUsable = account(email: "low@example.com", plan: "Pro", usage: lowUsableUsage)
    let exhausted = account(email: "done@example.com", plan: "Pro", usage: exhaustedUsage)
    let weeklyDead = account(email: "weekly-dead@example.com", plan: "Pro", usage: weeklyDeadUsage)

    // Usable-for-switch still requires both windows (or credits) — auto-switch only.
    #expect(!highWeekly.isUsableForSwitch)
    #expect(lowWeekly.isUsableForSwitch)
    #expect(usable.isUsableForSwitch)
    #expect(lowUsable.isUsableForSwitch)
    #expect(!exhausted.isUsableForSwitch)
    #expect(!weeklyDead.isUsableForSwitch)
    #expect(weeklyDead.isExhaustedForSwitch)
    #expect(weeklyDead.switchQuotaScore == -1)
    #expect(highWeekly.switchQuotaScore == 84_000)
    #expect(lowWeekly.switchQuotaScore == 2_014)
    #expect(usable.switchQuotaScore == 80_040)
    #expect(lowUsable.switchQuotaScore == 50_010)
    // Display sort is weekly-first: Wk84/5H0 ranks above Wk2/5H14 even though
    // only the latter is "usable" for switch.
    #expect(accountSortIsOrderedByWeeklyQuota(highWeekly, lowWeekly))
    #expect(!accountSortIsOrderedByWeeklyQuota(lowWeekly, highWeekly))
    #expect(accountSortIsOrderedByWeeklyQuota(usable, exhausted))
    #expect(!accountSortIsOrderedByWeeklyQuota(exhausted, usable))
    #expect(accountSortIsOrderedByWeeklyQuota(usable, lowUsable))
    #expect(!accountSortIsOrderedByWeeklyQuota(lowUsable, usable))
    #expect(accountSortIsOrderedByWeeklyQuota(usable, weeklyDead))
    #expect(accountSortIsOrderedByWeeklyQuota(highWeekly, weeklyDead))
}

@Test func accountIdentityDistinguishesWorkspacesForSameEmailAndSubject() {
    let personal = AccountIdentity(
        email: "shared@example.invalid",
        subject: "sub-shared",
        workspaceId: "ws-personal",
        workspaceName: nil
    )
    let business = AccountIdentity(
        email: "shared@example.invalid",
        subject: "sub-shared",
        workspaceId: "ws-acme",
        workspaceName: "Acme Corp"
    )
    let sameBusiness = AccountIdentity(
        email: "shared@example.invalid",
        subject: "sub-shared",
        workspaceId: "ws-acme",
        workspaceName: "Acme Corp"
    )
    let legacyNoWorkspace = AccountIdentity(
        email: "shared@example.invalid",
        subject: "sub-shared"
    )

    #expect(!personal.matches(business))
    #expect(business.matches(sameBusiness))
    #expect(business.matches(legacyNoWorkspace))
    #expect(business.displaySummary == "shared@example.invalid (Acme Corp)")
    #expect(personal.displaySummary == "shared@example.invalid")
}

@MainActor
@Test func authJSONIdentityExtractsBusinessAndPersonalWorkspaces() throws {
    func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    func makeAuthJSON(plan: String, accountId: String, orgTitle: String) throws -> Data {
        let header = base64URL(Data(#"{"alg":"none"}"#.utf8))
        let claims: [String: Any] = [
            "email": "member@example.invalid",
            "sub": "sub-1",
            "https://api.openai.com/auth": [
                "chatgpt_plan_type": plan,
                "chatgpt_account_id": accountId,
                "organizations": [
                    ["id": "org-1", "title": orgTitle, "is_default": true]
                ]
            ]
        ]
        let payload = base64URL(try JSONSerialization.data(withJSONObject: claims))
        let root: [String: Any] = [
            "tokens": [
                "access_token": "at-test",
                "refresh_token": "rt-test",
                "id_token": "\(header).\(payload).",
                "account_id": accountId
            ]
        ]
        return try JSONSerialization.data(withJSONObject: root)
    }

    let businessIdentity = AccountStore.identityFromAuthJSON(
        try makeAuthJSON(plan: "business", accountId: "ws-biz-1", orgTitle: "Acme Corp")
    )
    #expect(businessIdentity?.workspaceId == "ws-biz-1")
    #expect(businessIdentity?.workspaceName == "Acme Corp")
    #expect(businessIdentity?.planLabel == "Business")

    let teamIdentity = AccountStore.identityFromAuthJSON(
        try makeAuthJSON(plan: "team", accountId: "ws-team-1", orgTitle: "Beta Team")
    )
    #expect(teamIdentity?.planLabel == "Team")

    let freeIdentity = AccountStore.identityFromAuthJSON(
        try makeAuthJSON(plan: "free", accountId: "ws-free-1", orgTitle: "Personal")
    )
    #expect(freeIdentity?.planLabel == "Free")
    #expect(freeIdentity?.workspaceName == nil)

    let personalIdentity = AccountStore.identityFromAuthJSON(
        try makeAuthJSON(plan: "plus", accountId: "ws-personal-1", orgTitle: "Personal")
    )
    #expect(personalIdentity?.workspaceId == "ws-personal-1")
    #expect(personalIdentity?.workspaceName == nil)
    #expect(personalIdentity?.planLabel == "Plus")
}

@Test func accountIdentityDistinguishesFreeTeamAndBusinessBandsWithoutWorkspaceID() {
    let free = AccountIdentity(email: "member@example.invalid", subject: "sub-1", planLabel: "Free")
    let plus = AccountIdentity(email: "member@example.invalid", subject: "sub-1", planLabel: "Plus")
    let team = AccountIdentity(email: "member@example.invalid", subject: "sub-1", planLabel: "Team")
    let business = AccountIdentity(email: "member@example.invalid", subject: "sub-1", planLabel: "Business")

    #expect(!free.matches(team))
    #expect(!free.matches(business))
    #expect(!team.matches(business))
    #expect(free.matches(plus))
    #expect(business.displaySummary == "member@example.invalid (Business)")
}

@Test func savedAccountDisplayWorkspaceBadgeHidesPersonalAndSeparatesPlanGroups() {
    func row(plan: String, workspaceName: String? = nil) -> SavedAccount {
        SavedAccount(
            id: UUID(),
            provider: "open_ai",
            email: "member@example.invalid",
            name: nil,
            customLabel: nil,
            planLabel: plan,
            environment: "macos",
            isActive: false,
            archived: false,
            usage: nil,
            usageError: nil,
            workspaceId: "ws-\(plan.lowercased())",
            workspaceName: workspaceName
        )
    }
    let business = row(plan: "Business", workspaceName: "Acme Corp")
    let personal = row(plan: "Plus", workspaceName: "Personal")

    #expect(business.displayWorkspaceBadge == "Acme Corp")
    #expect(personal.displayWorkspaceBadge == nil)
    #expect(row(plan: "Pro").planGroupKey == "pro")
    #expect(row(plan: "Plus").planGroupKey == "plus")
    #expect(business.planGroupKey == "business")
    #expect(row(plan: "Team").planGroupKey == "team")
    #expect(row(plan: "Enterprise").planGroupKey == "enterprise")
    #expect(row(plan: "Free").planGroupKey == "free")
}
