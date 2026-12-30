//
//  ServerTaskScopeTests.swift
//  stashyTests
//
//  A chosen scope must never turn into the whole library: Auto Tag for one performer.
//  Covers `ServerTaskScope` in `stashy/Settings/ServerTaskOptions.swift`.
//

import Foundation
import Testing
@testable import stashy

@Suite("Auto Tag for one performer")
struct ServerTaskScopeTests {
    private func input(_ id: String, base: [String: Any] = [:], kind: ServerTaskKind = .autoTag) throws -> [String: Any] {
        try ServerTaskScope.performer(id: id).input(adding: base, to: kind, libraryFolders: [], supports031: true)
    }

    @Test("Sends exactly this performer")
    func sendsOnlyThePerformer() throws {
        let input = try input("42")
        #expect(input.count == 1)
        #expect(input["performers"] as? [String] == ["42"])
    }

    @Test("Drops everything the options page would add")
    func dropsTheWholeLibrarySelection() throws {
        let input = try input("42", base: ["performers": ["*"], "studios": ["*"], "tags": ["*"], "paths": ["/media"]])
        #expect(input.count == 1)
        #expect(input["performers"] as? [String] == ["42"])
    }

    @Test("Refuses anything but a numeric id", arguments: ["", " ", "*", " 42", "4 2", "42\n", "-1", "4*", "abc", "٤٢"])
    func refusesOtherIDs(id: String) {
        #expect(throws: ServerTaskScope.Failure.emptySelection) { try input(id) }
    }

    @Test("Is for Auto Tag only", arguments: [ServerTaskKind.scan, .generate])
    func refusesOtherTasks(kind: ServerTaskKind) {
        #expect(throws: ServerTaskScope.Failure.unsupported) { try input("42", kind: kind) }
    }
}
