import Foundation
import Testing

@testable import RelayBarApp

@Suite("AccountModelsEditorHelper Tests")
struct AccountModelsEditorTests {
    @Test("parse trims whitespace, supports comma/newline separators, and deduplicates preserving order")
    func parseDeduplicatesAndPreservesOrder() {
        let parsed = AccountModelsEditorHelper.parse(" gpt-4.1 , o4-mini,\ngpt-4.1, , gpt-5 ")
        #expect(parsed == ["gpt-4.1", "o4-mini", "gpt-5"])
    }

    @Test("toggle adds and removes individual models while preserving custom entries")
    func toggleAddsAndRemoves() {
        let afterAdd = AccountModelsEditorHelper.toggle("o4-mini", in: "custom-model, gpt-4.1")
        #expect(afterAdd == "custom-model, gpt-4.1, o4-mini")

        let afterRemove = AccountModelsEditorHelper.toggle("gpt-4.1", in: afterAdd)
        #expect(afterRemove == "custom-model, o4-mini")
    }

    @Test("addAll appends missing candidates without duplicating existing ones")
    func addAllMergesWithoutDuplicates() {
        let merged = AccountModelsEditorHelper.addAll(
            ["gpt-4.1", "gpt-5", "o4-mini"],
            to: "custom-alias, gpt-4.1"
        )
        #expect(merged == "custom-alias, gpt-4.1, gpt-5, o4-mini")
    }

    @Test("removeAll removes only specified candidates and preserves unrelated manual entries")
    func removeAllPreservesUnrelatedModels() {
        let updated = AccountModelsEditorHelper.removeAll(
            ["gpt-4.1", "o4-mini"],
            from: "custom-alias, gpt-4.1, gpt-5, o4-mini"
        )
        #expect(updated == "custom-alias, gpt-5")
    }

    @Test("filter matches case-insensitively and returns all models on empty query")
    func filterMatchesCaseInsensitively() {
        let models = ["glm-4.7", "gpt-4.1", "qwen3-coder-plus", "Qwen3-Max"]
        #expect(AccountModelsEditorHelper.filter(models, query: "   ") == models)
        #expect(AccountModelsEditorHelper.filter(models, query: "qwen3") == ["qwen3-coder-plus", "Qwen3-Max"])
        #expect(AccountModelsEditorHelper.filter(models, query: "nonexistent").isEmpty)
    }
}
