import XCTest
@testable import TavernPocket

final class ConversationSessionCacheTests: XCTestCase {
    private struct Projection: ConversationSessionCacheArtifact, Equatable { let revision: Int }
    private struct Height: ConversationSessionCacheArtifact { let points: Int }
    @MainActor private final class Clock {
        var timestamp: TimeInterval = 0
    }

    @MainActor func testArtifactsAreIsolatedByConversationAndConcreteType() {
        let cache = ConversationSessionCache()
        let first = cache.lease(for: UUID())
        let second = cache.lease(for: UUID())
        XCTAssertTrue(cache.retain(Projection(revision: 1), for: first, key: "projection", byteCost: 20))
        XCTAssertTrue(cache.retain(Projection(revision: 2), for: second, key: "projection", byteCost: 30))
        XCTAssertEqual(cache.value(for: first, key: "projection", as: Projection.self), Projection(revision: 1))
        XCTAssertEqual(cache.value(for: second, key: "projection", as: Projection.self), Projection(revision: 2))
        XCTAssertNil(cache.value(for: first, key: "projection", as: Height.self))
        XCTAssertTrue(cache.retain(Height(points: 180), for: first, key: "projection", byteCost: 8))
        XCTAssertNil(cache.value(for: first, key: "projection", as: Projection.self))
        XCTAssertEqual(cache.value(for: first, key: "projection", as: Height.self)?.points, 180)
        XCTAssertEqual(cache.retainedArtifactBytes, 38)
    }

    @MainActor func testBudgetEvictsWholeLeastRecentlyReadConversation() {
        var limits = ConversationSessionCache.Limits()
        limits.artifactByteLimit = 100
        let cache = ConversationSessionCache(limits: limits)
        let first = cache.lease(for: UUID())
        let second = cache.lease(for: UUID())
        let third = cache.lease(for: UUID())
        XCTAssertTrue(cache.retain(Projection(revision: 1), for: first, key: "projection", byteCost: 35))
        XCTAssertTrue(cache.retain(Height(points: 80), for: first, key: "height", byteCost: 5))
        XCTAssertTrue(cache.retain(Projection(revision: 2), for: second, key: "projection", byteCost: 40))
        XCTAssertNotNil(cache.value(for: first, key: "projection", as: Projection.self))
        XCTAssertTrue(cache.retain(Projection(revision: 3), for: third, key: "projection", byteCost: 40))
        XCTAssertNil(cache.value(for: second, key: "projection", as: Projection.self))
        XCTAssertNotNil(cache.value(for: first, key: "height", as: Height.self))
        XCTAssertNotNil(cache.value(for: third, key: "projection", as: Projection.self))
        XCTAssertEqual(cache.retainedArtifactBytes, 80)
        // Eviction releases warm values only; a still-mounted page may publish
        // another valid snapshot using its existing lease.
        XCTAssertTrue(cache.isCurrent(second))
    }

    @MainActor func testConversationAndPerConversationLimitsBoundZeroCostArtifacts() {
        var limits = ConversationSessionCache.Limits()
        limits.conversationLimit = 1
        limits.artifactsPerConversation = 1
        let cache = ConversationSessionCache(limits: limits)
        let first = cache.lease(for: UUID())
        let second = cache.lease(for: UUID())
        XCTAssertTrue(cache.retain(Projection(revision: 1), for: first, key: "projection", byteCost: 0))
        XCTAssertFalse(cache.retain(Height(points: 50), for: first, key: "height", byteCost: 0))
        XCTAssertTrue(cache.retain(Projection(revision: 2), for: first, key: "projection", byteCost: 0))
        XCTAssertEqual(cache.value(for: first, key: "projection", as: Projection.self)?.revision, 2)
        XCTAssertTrue(cache.retain(Projection(revision: 3), for: second, key: "projection", byteCost: 0))
        XCTAssertNil(cache.value(for: first, key: "projection", as: Projection.self))
        XCTAssertEqual(cache.value(for: second, key: "projection", as: Projection.self)?.revision, 3)
    }

    @MainActor func testInvalidWritesPreservePreviouslyRetainedSnapshotAndAccounting() {
        var limits = ConversationSessionCache.Limits()
        limits.artifactByteLimit = 50
        let cache = ConversationSessionCache(limits: limits)
        let lease = cache.lease(for: UUID())
        XCTAssertTrue(cache.retain(Projection(revision: 1), for: lease, key: "projection", byteCost: 40))
        XCTAssertFalse(cache.retain(Projection(revision: 2), for: lease, key: "projection", byteCost: 51))
        XCTAssertFalse(cache.retain(Projection(revision: 3), for: lease, key: "projection", byteCost: -1))
        XCTAssertFalse(cache.retain(Projection(revision: 4), for: lease, key: "", byteCost: 1))
        XCTAssertFalse(cache.retain(Projection(revision: 5), for: lease, key: String(repeating: "界", count: 43), byteCost: 1))
        XCTAssertEqual(cache.value(for: lease, key: "projection", as: Projection.self)?.revision, 1)
        XCTAssertEqual(cache.retainedArtifactBytes, 40)
        XCTAssertTrue(cache.retain(Projection(revision: 6), for: lease, key: "projection", byteCost: 10))
        XCTAssertEqual(cache.retainedArtifactBytes, 10)
    }

    @MainActor func testIdleExpiryIsLazyAndSuccessfulAccessExtendsItsLifetime() throws {
        let clock = Clock()
        var limits = ConversationSessionCache.Limits()
        limits.idleTimeToLive = 10
        let cache = ConversationSessionCache(limits: limits, now: { clock.timestamp })
        let first = cache.lease(for: UUID())
        let second = cache.lease(for: UUID())
        XCTAssertTrue(cache.retain(Projection(revision: 1), for: first, key: "projection", byteCost: 20))
        XCTAssertTrue(cache.retain(Projection(revision: 2), for: second, key: "projection", byteCost: 30))
        let resource = try XCTUnwrap(cache.resourceScope(for: first))
        clock.timestamp = 9
        XCTAssertNotNil(cache.value(for: first, key: "projection", as: Projection.self))
        XCTAssertTrue(cache.resourceScope(for: first) === resource)
        clock.timestamp = 10
        XCTAssertNil(cache.value(for: second, key: "projection", as: Projection.self))
        XCTAssertEqual(cache.retainedArtifactBytes, 20)
        clock.timestamp = 19
        XCTAssertNil(cache.value(for: first, key: "projection", as: Projection.self))
        XCTAssertFalse(cache.resourceScope(for: first) === resource)
        XCTAssertEqual(cache.retainedArtifactBytes, 0)
        XCTAssertTrue(cache.isCurrent(first))
    }

    @MainActor func testDeletionAndRecoveryRejectLateSnapshotsFromOldPages() throws {
        let cache = ConversationSessionCache()
        let conversationID = UUID()
        let deleted = cache.lease(for: conversationID)
        let other = cache.lease(for: UUID())
        XCTAssertTrue(cache.retain(Projection(revision: 1), for: deleted, key: "projection", byteCost: 10))
        let oldResource = try XCTUnwrap(cache.resourceScope(for: deleted))
        cache.invalidate(conversationID: conversationID)
        XCTAssertFalse(cache.isCurrent(deleted))
        XCTAssertTrue(cache.isCurrent(other))
        XCTAssertFalse(cache.retain(Projection(revision: 2), for: deleted, key: "projection", byteCost: 10))
        XCTAssertNil(cache.value(for: deleted, key: "projection", as: Projection.self))
        XCTAssertNil(cache.resourceScope(for: deleted))
        let recreated = cache.lease(for: conversationID)
        XCTAssertTrue(cache.isCurrent(recreated))
        XCTAssertFalse(cache.resourceScope(for: recreated) === oldResource)
        XCTAssertTrue(cache.retain(Projection(revision: 3), for: recreated, key: "projection", byteCost: 10))
        cache.invalidateAll()
        XCTAssertFalse(cache.isCurrent(recreated))
        XCTAssertFalse(cache.isCurrent(other))
        XCTAssertFalse(cache.retain(Projection(revision: 4), for: recreated, key: "projection", byteCost: 10))
        XCTAssertEqual(cache.retainedArtifactBytes, 0)
        XCTAssertTrue(cache.isCurrent(cache.lease(for: conversationID)))
    }

    @MainActor func testBackgroundAndPressureReleaseOnlyPoolOwnershipAndKeepPageLeasesValid() throws {
        let cache = ConversationSessionCache()
        let lease = cache.lease(for: UUID())
        let activeResource = try XCTUnwrap(cache.resourceScope(for: lease))
        weak var heldByPage: HelperResourceCacheScope?
        heldByPage = activeResource
        XCTAssertTrue(cache.retain(Projection(revision: 1), for: lease, key: "projection", byteCost: 10))
        cache.setApplicationActive(false)
        XCTAssertTrue(cache.isCurrent(lease))
        XCTAssertEqual(cache.retainedArtifactBytes, 0)
        XCTAssertNil(cache.value(for: lease, key: "projection", as: Projection.self))
        XCTAssertNil(cache.resourceScope(for: lease))
        XCTAssertFalse(cache.retain(Projection(revision: 2), for: lease, key: "projection", byteCost: 10))
        XCTAssertTrue(heldByPage === activeResource)
        cache.setApplicationActive(true)
        let resumedResource = try XCTUnwrap(cache.resourceScope(for: lease))
        XCTAssertFalse(resumedResource === activeResource)
        XCTAssertTrue(cache.retain(Projection(revision: 3), for: lease, key: "projection", byteCost: 10))
        cache.releaseForMemoryPressure()
        XCTAssertTrue(cache.isCurrent(lease))
        XCTAssertEqual(cache.retainedArtifactBytes, 0)
        XCTAssertNil(cache.value(for: lease, key: "projection", as: Projection.self))
        XCTAssertTrue(heldByPage === activeResource)
        XCTAssertFalse(cache.resourceScope(for: lease) === resumedResource)
        XCTAssertTrue(cache.retain(Projection(revision: 4), for: lease, key: "projection", byteCost: 10))
    }

    @MainActor func testResourceScopesHaveIndependentConversationIsolationAndLRU() throws {
        var limits = ConversationSessionCache.Limits()
        limits.resourceScopeLimit = 2
        let cache = ConversationSessionCache(limits: limits)
        let first = cache.lease(for: UUID())
        let second = cache.lease(for: UUID())
        let third = cache.lease(for: UUID())
        let firstResource = try XCTUnwrap(cache.resourceScope(for: first))
        let secondResource = try XCTUnwrap(cache.resourceScope(for: second))
        XCTAssertFalse(firstResource === secondResource)
        XCTAssertTrue(cache.resourceScope(for: first) === firstResource)
        XCTAssertNotNil(cache.resourceScope(for: third))
        XCTAssertTrue(cache.resourceScope(for: first) === firstResource)
        XCTAssertFalse(cache.resourceScope(for: second) === secondResource)
        // A distinct AppStore pool must not share cookies or HTTP cache scopes.
        let anotherStoreCache = ConversationSessionCache(limits: limits)
        XCTAssertFalse(anotherStoreCache.resourceScope(for: anotherStoreCache.lease(for: first.conversationID)) === firstResource)
    }

    @MainActor func testIdleResourceScopeIsReleasedWhenPoolDropsItsLastOwner() {
        let cache = ConversationSessionCache()
        let lease = cache.lease(for: UUID())
        weak var idleScope: HelperResourceCacheScope?
        do {
            let scope = cache.resourceScope(for: lease)
            idleScope = scope
        }
        XCTAssertNotNil(idleScope)
        cache.releaseForMemoryPressure()
        XCTAssertNil(idleScope)
        XCTAssertTrue(cache.isCurrent(lease))
    }
}
