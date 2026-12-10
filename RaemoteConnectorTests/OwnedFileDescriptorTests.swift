import Darwin
import Foundation
import Testing
@testable import Raemote_Connector

/// Build 15 crashed with a Swift runtime failure inside SwiftNIO's
/// `Posix.close` (`preconditionIsNotUnacceptableErrnoOnClose`) because an SSH
/// transport released the same two pipe descriptors twice: `close()` first, then
/// `deinit`. The kernel had already recycled the numbers into the next
/// session's pipe, so NIO closed a descriptor that was no longer its own.
///
/// These tests pin the rule that made it impossible: a descriptor is released
/// exactly once, and a released one never hands out a duplicate.
struct OwnedFileDescriptorTests {

    /// Counts releases without keeping real descriptors alive.
    private final class Releases: @unchecked Sendable {
        private let lock = NSLock()
        private var descriptors: [Int32] = []

        var values: [Int32] {
            lock.lock(); defer { lock.unlock() }
            return descriptors
        }

        func record(_ descriptor: Int32) {
            lock.lock(); descriptors.append(descriptor); lock.unlock()
            _ = Darwin.close(descriptor)
        }
    }

    private func makePipe() -> (read: Int32, write: Int32) {
        var fds = [Int32](repeating: 0, count: 2)
        #expect(pipe(&fds) == 0)
        return (fds[0], fds[1])
    }

    @Test func closesOnlyOnce() {
        let releases = Releases()
        let pipe = makePipe()
        defer { _ = Darwin.close(pipe.read) }

        let owner = OwnedFileDescriptor(pipe.write, closeDescriptor: releases.record)
        owner.close()
        owner.close()
        owner.close()

        #expect(releases.values == [pipe.write])
        #expect(!owner.isOpen)
    }

    /// The crash path: `close()` released the descriptors, then the object was
    /// deallocated and released them again.
    @Test func deinitAfterCloseDoesNotReleaseAgain() {
        let releases = Releases()
        let pipe = makePipe()
        defer { _ = Darwin.close(pipe.read) }

        var owner: OwnedFileDescriptor? = OwnedFileDescriptor(
            pipe.write,
            closeDescriptor: releases.record
        )
        owner?.close()
        owner = nil

        #expect(releases.values == [pipe.write])
    }

    /// A transport that is dropped without an explicit `close()` must still
    /// release both of its ends — once.
    @Test func deinitReleasesWhenCloseWasNeverCalled() {
        let releases = Releases()
        let pipe = makePipe()
        defer { _ = Darwin.close(pipe.read) }

        var owner: OwnedFileDescriptor? = OwnedFileDescriptor(
            pipe.write,
            closeDescriptor: releases.record
        )
        #expect(owner?.isOpen == true)
        owner = nil

        #expect(releases.values == [pipe.write])
    }

    @Test func duplicateIsNilAfterClose() {
        let releases = Releases()
        let pipe = makePipe()
        defer { _ = Darwin.close(pipe.read) }

        let owner = OwnedFileDescriptor(pipe.write, closeDescriptor: releases.record)
        let duplicate = owner.duplicate()
        #expect(duplicate != nil)
        if let duplicate { _ = Darwin.close(duplicate) }

        owner.close()
        #expect(owner.duplicate() == nil)
    }

    /// A duplicate keeps the pipe usable on its own: the original may be closed
    /// while a write is in flight, and the duplicate still reaches the reader.
    @Test func duplicateSurvivesClosingTheOriginal() throws {
        let releases = Releases()
        let pipe = makePipe()
        defer { _ = Darwin.close(pipe.read) }

        let owner = OwnedFileDescriptor(pipe.write, closeDescriptor: releases.record)
        let duplicate = try #require(owner.duplicate())

        owner.close()
        let bytes = Data("still here".utf8)
        let written = bytes.withUnsafeBytes { raw in
            write(duplicate, raw.baseAddress, raw.count)
        }
        _ = Darwin.close(duplicate)
        #expect(written == bytes.count)

        var buffer = [UInt8](repeating: 0, count: bytes.count)
        let read0 = read(pipe.read, &buffer, buffer.count)
        #expect(read0 == bytes.count)
        #expect(Data(buffer) == bytes)
    }
}
