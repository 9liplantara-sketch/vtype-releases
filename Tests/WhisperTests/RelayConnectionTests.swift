import XCTest
@testable import Whisper

final class RelayConnectionTests: XCTestCase {
    func testPersonalUseDefaultsToDirectConnection() {
        let defaults = UserDefaults(suiteName: "relay-default-\(UUID().uuidString)")!
        defaults.register(defaults: [
            PrefKey.apiConnectionMode: APIConnectionMode.direct.rawValue
        ])
        XCTAssertEqual(
            APIConnectionMode(rawValue: defaults.string(forKey: PrefKey.apiConnectionMode) ?? "") ?? .direct,
            .direct
        )
        XCTAssertEqual(APIConnectionMode.direct.label, "このMacのAPIキーで直接接続")
    }

    func testRelayErrorsDoNotIncludeSecretsOrTranscripts() {
        let error = RelayClient.ClientError.http(500, "secret-body")
        XCTAssertFalse(error.localizedDescription.contains("secret-body"))
        XCTAssertFalse(error.localizedDescription.contains("gsk_"))
    }

    func testMonthlyBudgetAndTemporaryRateLimitHaveDifferentMessages() {
        let budget = RelayRateLimit.failure(status: 429, body: #"{"error":"org_limit"}"#, headers: [:])
        let user = RelayRateLimit.failure(status: 429, body: #"{"error":"user_limit"}"#, headers: [:])
        let upstream = RelayRateLimit.failure(status: 429, body: #"{"error":"upstream_asr_failed"}"#, headers: [:])
        XCTAssertEqual(RelayRateLimit.message(for: RelayRateLimit.kind(of: budget)), "月額予算の上限に達しました")
        XCTAssertEqual(RelayRateLimit.message(for: RelayRateLimit.kind(of: user)), "このアカウントの利用上限に達しました")
        XCTAssertEqual(RelayRateLimit.message(for: RelayRateLimit.kind(of: upstream)), "APIが一時的に混み合っています")
        XCTAssertNil(RelayRateLimit.automaticRetryDelay(for: budget, retriesAlready: 0))
        XCTAssertNil(RelayRateLimit.automaticRetryDelay(for: user, retriesAlready: 0))
    }

    func testTemporaryRateLimitRetriesOnceAndHonorsRetryAfter() {
        let short = RelayRateLimit.failure(
            status: 429,
            body: #"{"error":"upstream_asr_failed"}"#,
            headers: ["Retry-After": "4"]
        )
        XCTAssertEqual(RelayRateLimit.automaticRetryDelay(for: short, retriesAlready: 0), 4)
        XCTAssertNil(RelayRateLimit.automaticRetryDelay(for: short, retriesAlready: 1))

        let long = RelayRateLimit.failure(
            status: 429,
            body: #"{"error":"upstream_asr_failed"}"#,
            headers: ["Retry-After": "120"]
        )
        XCTAssertNil(RelayRateLimit.automaticRetryDelay(for: long, retriesAlready: 0))

        let daily = RelayRateLimit.failure(
            status: 429,
            body: #"{"error":"upstream_asr_failed","limitKind":"requests_per_day"}"#,
            headers: ["Retry-After": "2"]
        )
        XCTAssertNil(RelayRateLimit.automaticRetryDelay(for: daily, retriesAlready: 0))

        let missing = RelayRateLimit.failure(status: 429, body: #"{"error":"upstream_asr_failed"}"#, headers: [:])
        XCTAssertEqual(RelayRateLimit.automaticRetryDelay(for: missing, retriesAlready: 0), RelayRateLimit.fallbackWait)
    }

    func testOnDeviceFallbackSkipsBudgetAndAccountFailures() {
        XCTAssertTrue(GroqAvailability.allowsOnDeviceFallback(
            RelayClient.ClientError.limited(RelayRateLimit.failure(status: 429, body: #"{"error":"upstream_asr_failed"}"#, headers: [:]))
        ))
        XCTAssertTrue(GroqAvailability.allowsOnDeviceFallback(RelayClient.ClientError.http(502, #"{"error":"upstream_asr_failed"}"#)))
        XCTAssertTrue(GroqAvailability.allowsOnDeviceFallback(URLError(.notConnectedToInternet)))
        XCTAssertFalse(GroqAvailability.allowsOnDeviceFallback(
            RelayClient.ClientError.limited(RelayRateLimit.failure(status: 429, body: #"{"error":"org_limit"}"#, headers: [:]))
        ))
        XCTAssertFalse(GroqAvailability.allowsOnDeviceFallback(
            RelayClient.ClientError.limited(RelayRateLimit.failure(status: 429, body: #"{"error":"user_limit"}"#, headers: [:]))
        ))
        XCTAssertFalse(GroqAvailability.allowsOnDeviceFallback(RelayClient.ClientError.http(401, #"{"error":"invalid_ticket"}"#)))
        XCTAssertFalse(GroqAvailability.allowsOnDeviceFallback(RelayClient.ClientError.http(403, #"{"error":"vtype_disabled"}"#)))
        XCTAssertFalse(GroqAvailability.allowsOnDeviceFallback(RelayClient.ClientError.empty))
    }

    func testGroqResetDurationAndCooldown() {
        XCTAssertEqual(GroqAvailability.parseReset("23h45m36s"), 23 * 3600 + 45 * 60 + 36)
        XCTAssertEqual(GroqAvailability.parseReset("2m59.56s") ?? 0, 179.56, accuracy: 0.001)
        XCTAssertEqual(GroqAvailability.parseReset("7.66s") ?? 0, 7.66, accuracy: 0.001)

        let suite = "groq-cooldown-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        XCTAssertFalse(GroqAvailability.isBlocked(now: now, defaults: defaults))
        let until = GroqAvailability.unavailableUntil(
            retryAfter: nil,
            resetRequests: "1h",
            limitKind: "requests_per_day",
            remainingRequests: "0",
            now: now
        )
        GroqAvailability.block(until: until, defaults: defaults)
        XCTAssertTrue(GroqAvailability.isBlocked(now: now.addingTimeInterval(30), defaults: defaults))
        XCTAssertFalse(GroqAvailability.isBlocked(now: now.addingTimeInterval(3601), defaults: defaults))
    }

    func testLongOnDeviceAudioIsSplitWithoutGapsOrOverlap() {
        let rate = 16_000
        var samples = [Float](repeating: 0.2, count: rate * 130)
        // Quiet points near 50 and 100 seconds.
        for second in [48, 98] {
            let start = second * rate
            for index in start..<(start + rate / 2) {
                samples[index] = 0
            }
        }
        let ranges = AppleSpeechTranscriber.chunkRanges(samples: samples)
        XCTAssertGreaterThan(ranges.count, 1)
        XCTAssertEqual(ranges.first?.lowerBound, 0)
        XCTAssertEqual(ranges.last?.upperBound, samples.count)
        for index in 1..<ranges.count {
            XCTAssertEqual(ranges[index].lowerBound, ranges[index - 1].upperBound)
        }
        for range in ranges {
            XCTAssertLessThanOrEqual(range.count, rate * 50)
        }
        XCTAssertEqual(AppleSpeechTranscriber.join(["前半です。", "後半です。"]), "前半です。後半です。")
        XCTAssertEqual(AppleSpeechTranscriber.chunkRanges(samples: Array(samples.prefix(rate * 10))).count, 1)
    }
}
