"""Compiler-specific declaration inventory, independent of execution counts."""

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from swift_test_conditions import (active, compiler_version, host_counts, host_filter_selection,
                                   runtime_selection)


def declaration(target, identifier, file, conditions=()):
    return {"target": target, "identifier": identifier, "file": "Tests/" + target + "/" + file,
            "conditionalContexts": list(conditions)}


FILTER_INVENTORY = {"tests": [
    declaration("SchedulerModuleTests", "SchedulerTests/runs()", "SchedulerTests.swift"),
    # Selected only through its file name: the type name does not match.
    declaration("SchedulerModuleTests", "AdmissionTests/admits(policy:)", "SchedulerTests.swift"),
    declaration("ScopeModuleTests", "ScopeTests/closes()", "ScopeTests.swift"),
    declaration("ScopeModuleTests", "Outer/Inner/nested()", "ScopeTests.swift"),
    declaration("ScopeModuleTests", "fileScope()", "ScopeTests.swift"),
    declaration("ScopeModuleTests", "OtherTests/unrelated()", "OtherTests.swift"),
    declaration("GatedModuleTests", "GatedTests/newCompiler()", "ScopeTests+Gated.swift",
                ["#if compiler(>=6.4)"]),
]}


class SwiftTestConditionsTests(unittest.TestCase):
    def test_reviewed_compiler_identity_requires_actual_version_output(self):
        for output, expected in (("Swift version 6.3 (swift-6.3-RELEASE)", "6.3"),
                                 ("Apple Swift version 6.4.1 (swiftlang-fixture); Xcode 27", "6.4")):
            self.assertEqual(compiler_version(output), expected)
        for output in (None, "6.4", "Xcode 27", "Swift version 6.5", "Swift version 6.40",
                       "Swift version 6.4-development", "Swift version 6.3\nSwift version 6.4"):
            with self.subTest(output=output), self.assertRaises(ValueError):
                compiler_version(output)

    def test_host_counts_include_parameterized_declaration_once_and_full_uses_64(self):
        tests = [{"target": "InnoFlowTests", "identifier": identifier,
                  "conditionalContexts": conditions} for identifier, conditions in (
            ("EffectTimingBaselineGate/timing()", []), ("CommonTests/parameterized(value:)", []),
            ("CompiledHarnessCacheTests/preservesProcessIsolation()", ["#if os(macOS) || os(Linux)"]),
            ("CollectionRowRemovalTests/hostedRowSurvivesRemoval(container:content:)", ["#if canImport(AppKit)"]),
            ("ConditionalTests/didSet()", ["#if compiler(>=6.4)"]))]
        self.assertEqual(host_counts({"tests": tests}), {"6.3": 4, "6.4": 5, "full-principle": 11})
        tests[-1]["conditionalContexts"] = ["#if os(macOS)"]
        with self.assertRaises(ValueError):
            host_counts({"tests": tests})

    def test_filter_selects_by_type_name_and_by_source_file_name(self):
        old = host_filter_selection(FILTER_INVENTORY, "SchedulerTests|ScopeTests", "6.3")
        self.assertEqual(old, {
            "count": 5,
            "targets": ["SchedulerModuleTests", "ScopeModuleTests"],
            "suites": ["SchedulerModuleTests.AdmissionTests", "SchedulerModuleTests.SchedulerTests",
                       "ScopeModuleTests", "ScopeModuleTests.Outer.Inner", "ScopeModuleTests.ScopeTests"]})
        # Counting the declarations whose type name matches would report two.
        by_type_name = [test for test in FILTER_INVENTORY["tests"]
                        if test["identifier"].split("/")[0] in ("SchedulerTests", "ScopeTests")]
        self.assertEqual(len(by_type_name), 2)
        new = host_filter_selection(FILTER_INVENTORY, "SchedulerTests|ScopeTests", "6.4")
        self.assertEqual((new["count"], new["targets"][0], new["suites"][0]),
                         (6, "GatedModuleTests", "GatedModuleTests.GatedTests"))
        self.assertEqual(len(new["targets"]), 3)

    def test_filter_matches_module_names_and_none_selects_every_active_declaration(self):
        module = host_filter_selection(FILTER_INVENTORY, "ScopeModuleTests", "6.3")
        self.assertEqual((module["count"], module["targets"]), (4, ["ScopeModuleTests"]))
        self.assertEqual(host_filter_selection(FILTER_INVENTORY, None, "6.3")["count"], 6)
        whole = host_filter_selection(FILTER_INVENTORY, None, "6.4")
        self.assertEqual((whole["count"], len(whole["targets"])), (7, 3))
        # A function name or an argument label is part of the test ID too.
        self.assertEqual(host_filter_selection(FILTER_INVENTORY, "policy", "6.3")["count"], 1)

    def test_filter_rejects_unreviewed_patterns_and_dead_alternatives(self):
        for pattern in ("", "Scheduler.*", "SchedulerTests|SchedulerTests", "SchedulerTests/runs",
                        "1Tests", "Scope Tests", "ScopeTests.swift", "SchedulerTests||ScopeTests",
                        "SchedulerTests|", 3, ["SchedulerTests"]):
            with self.subTest(pattern=pattern), self.assertRaises(ValueError):
                host_filter_selection(FILTER_INVENTORY, pattern, "6.3")
        with self.assertRaisesRegex(ValueError, "selects no declaration: PhantomTests"):
            host_filter_selection(FILTER_INVENTORY, "SchedulerTests|PhantomTests", "6.3")
        # The gated declaration is the only match of this alternative.
        with self.assertRaisesRegex(ValueError, "selects no declaration: Gated"):
            host_filter_selection(FILTER_INVENTORY, "Gated", "6.3")
        self.assertEqual(host_filter_selection(FILTER_INVENTORY, "Gated", "6.4")["count"], 1)
        for version in (None, "6.5", "6", 6.4):
            with self.subTest(version=version), self.assertRaises(ValueError):
                host_filter_selection(FILTER_INVENTORY, "SchedulerTests", version)

    def test_nested_unknown_or_alternative_branches_fail_closed(self):
        for contexts in (["#else "], ["#elseif compiler(>=6.4)"],
                         ["#if compiler(>=6.4)", "#if CUSTOM"], ["#if swift(>=6.4)"],
                         ["#if os(macOS) || os(Linux)"], ["#if canImport(AppKit)"], None, {}):
            with self.subTest(contexts=contexts), self.assertRaises(ValueError):
                active(contexts, "6.4", host=True, identifier="Other/test()")
        # A reviewed host-only declaration keeps exactly its own condition, and
        # only a host run selects it.
        for identifier, contexts in (
                ("CompiledHarnessCacheTests/preservesProcessIsolation()", ["#if canImport(AppKit)"]),
                ("CollectionRowRemovalTests/hostedRowSurvivesRemoval(container:content:)",
                 ["#if os(macOS) || os(Linux)"])):
            with self.subTest(identifier=identifier), self.assertRaises(ValueError):
                active(contexts, "6.4", host=True, identifier=identifier)
        with self.assertRaises(ValueError):
            active(["#if canImport(AppKit)"], "6.4",
                   identifier="CollectionRowRemovalTests/hostedRowSurvivesRemoval(container:content:)")
        # Every reviewed AppKit-hosted test is selected by a host run only,
        # and only with its own condition.
        for identifier in ("BindingTransactionTests/hostedUpdateCarriesTheBindingTransaction(target:write:)",
                           "CollectionRowRemovedSendTests/bindingSetterOfRemovedRow(container:)",
                           "CollectionRowRemovedSendTests/onDisappearSendOfRemovedRow(container:)",
                           "CollectionRowUnreadValueRemovalTests/hostedRowChangedThenRemoved(container:content:)",
                           "CollectionRowViewedRemovalTests/hostedRowRemovedWhileAnotherValueInvalidatesIt(container:invalidation:)",
                           "CollectionRowViewedRemovalTests/hostedRowReadThroughASelectionRemovedWhileAnotherValueInvalidatesIt(invalidation:kind:)"):
            with self.subTest(identifier=identifier):
                self.assertTrue(active(["#if canImport(AppKit)"], "6.3", host=True, identifier=identifier))
                for contexts, host in ((["#if canImport(AppKit)"], False),
                                       (["#if os(macOS) || os(Linux)"], True)):
                    with self.assertRaises(ValueError):
                        active(contexts, "6.4", host=host, identifier=identifier)

    def test_runtime_preserves_union_and_selects_diagnostics_exactly(self):
        inventory = {"expectedTestIdentifiers": ["A/common()", "B/new()"],
                     "expectedFailureTestIdentifiers": ["B/new()"],
                     "conditionalContextsByIdentifier": {"B/new()": ["#if compiler(>=6.4)"]}}
        old = runtime_selection(inventory, "Swift version 6.3")
        new = runtime_selection(inventory, "Swift version 6.4")
        self.assertEqual(old["expectedTestIdentifiers"], ["A/common()"])
        self.assertEqual(old["expectedFailureTestIdentifiers"], [])
        self.assertEqual(new["expectedTestIdentifiers"], inventory["expectedTestIdentifiers"])
        self.assertEqual(new["expectedFailureTestIdentifiers"], ["B/new()"])
        self.assertEqual(len(inventory["expectedTestIdentifiers"]), 2)


if __name__ == "__main__":
    unittest.main()
