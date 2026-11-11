// Standalone test runner: this Mac has Command Line Tools, without Xcode's XCTest framework.
import Foundation
import RecordiCore
var failures = 0
func fail(_ message: String, _ file: StaticString, _ line: UInt) { failures += 1; print("FAIL \(file):\(line): \(message)") }
func checkEqual<T: Equatable>(_ a: @autoclosure () throws -> T, _ b: T, file: StaticString = #filePath, line: UInt = #line) {
    do { let value = try a(); if value != b { fail("\(value) != \(b)", file, line) } } catch { fail(error.localizedDescription, file, line) }
}
func checkTrue(_ a: @autoclosure () throws -> Bool, file: StaticString = #filePath, line: UInt = #line) { checkEqual(try a(), true, file: file, line: line) }
func checkFalse(_ a: @autoclosure () throws -> Bool, file: StaticString = #filePath, line: UInt = #line) { checkEqual(try a(), false, file: file, line: line) }
func checkNil<T>(_ a: @autoclosure () throws -> T?, file: StaticString = #filePath, line: UInt = #line) {
    do { if try a() != nil { fail("Expected nil", file, line) } } catch { fail(error.localizedDescription, file, line) }
}
func checkNotNil<T>(_ a: @autoclosure () throws -> T?, file: StaticString = #filePath, line: UInt = #line) {
    do { if try a() == nil { fail("Expected value", file, line) } } catch { fail(error.localizedDescription, file, line) }
}
func checkThrows<T>(_ a: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line) {
    do { _ = try a(); fail("Expected error", file, line) } catch {}
}
func unwrap<T>(_ a: T?) throws -> T { guard let a else { throw RecordiError("Expected value") }; return a }
let suite = CoreTests()
let tests: [(String, () throws -> Void)] = [
    ("release metadata and monotonic update checks", suite.testReleaseUpdates),
    ("three-channel hardware microphone format, callback and resampling", suite.testMultichannelMicrophone),
    ("capture resumes after a worker stall exceeds queue capacity", suite.testCaptureResumesAfterLongWorkerStall),
    ("bounded asynchronous disk writer and failure reporting", suite.testBufferedAudioWriter),
    ("capture recovery preserves timing across overload gaps", suite.testOverloadTimelineRecovery),
    ("storage reserves cleanup space and warns before stopping", suite.testRecordingStoragePolicy),
    ("Bluetooth route settling and same-device format changes", suite.testAudioRouteSettling),
    ("capture ring format, wraparound and overflow protection", suite.testCaptureBufferFormatOrderingAndOverflow),
    ("capture callbacks continue during a blocked worker", suite.testCaptureCallbackSurvivesWorkerStall),
    ("controlled cleanup and compression comparison", suite.testControlledAudioComparison),
    ("continuous 48 kHz conversion across device rates and callback sizes", suite.testContinuousCaptureResampling),
    ("stereo capture includes both channels without gain boost", suite.testCaptureStereoDownmix),
    ("48 kHz cleanup reduces echo without muting overlapping speech", suite.testCleanupEchoAndDoubleTalk),
    ("capture clock drift, gaps and independent channels", suite.testCaptureClockDriftAndGap),
    ("cleanup leaves system audio intact and preserves duration", suite.testCleanupPreservesSystemAndDuration),
    ("gentle microphone noise cleanup and quiet speech", suite.testCleanupNoiseAndQuietSpeech),
    ("quiet real speech survives cleanup", suite.testCleanupRealQuietSpeech),
    ("native AAC compression, transcription, waveform and import", suite.testCompressedRecordingAndTranscription),
    ("original recovery, deletion and failure protection", suite.testArchiveRecoveryDeletionAndFailure),
    ("connector enumeration, Unicode chunks and coverage", suite.testConnectorEnumerationSearchAndCoverage),
    ("connector rejects changed, missing and unsafe sources", suite.testConnectorChangedMissingAndUnsafeSources),
    ("connector protocol and read-only empty home", suite.testConnectorProtocolAndEmptyHome),
    ("AI connection setup preserves other settings", suite.testAIConnectionSettingsPreserveOtherClients),
    ("transcript metadata exports portable organization only", suite.testTranscriptMetadataExportsPortableOrganizationOnly),
    ("transcript metadata no-op, edits, renames and removal", suite.testTranscriptMetadataNoOpEditsRenamesAndRemoval),
    ("transcript metadata failed export preserves previous copy", suite.testTranscriptMetadataFailedExportPreservesPreviousCopy),
    ("transcript metadata restores on another Mac without audio", suite.testTranscriptMetadataRestoresOnAnotherMacWithoutAudio),
    ("transcript metadata bootstraps a copied folder in place", suite.testTranscriptMetadataBootstrapsCopiedFolderInPlace),
    ("transcript metadata rejects invalid and nonempty input", suite.testTranscriptMetadataRestoreRejectsInvalidAndNonemptyInput),
    ("transcript metadata rolls back a failed import", suite.testTranscriptMetadataRestoreRollsBackFailedImport),
    ("backup captures live WAL metadata and finished files only", suite.testBackupCapturesLiveLibraryAndOnlyFinishedFiles),
    ("backup incremental copies and historical recovery", suite.testBackupIsIncrementalAndEarlierSnapshotsSurviveChanges),
    ("backup cancellation and unsafe source protection", suite.testBackupCancellationAndUnsafeSourcesDoNotPublish),
    ("backup restore preserves organization and completion history", suite.testBackupRestorePreservesOrganizationAndRenamedCompletion),
    ("backup restore refuses nonempty destinations", suite.testBackupRestoreRefusesNonemptyDestinationsWithoutChanges),
    ("backup restore rejects tampering and path traversal", suite.testBackupRestoreRejectsTamperingAndPathTraversal),
    ("backup restore rolls back a failed library import", suite.testBackupRestoreRollsBackFailedDatabaseImport),
    ("people grouping, unique meeting counts and latest date", suite.testPeopleGroupingAndMeetingCounts),
    ("people identity preserves distinct names", suite.testPeopleIdentityPreservesDistinctNames),
    ("people avatar initials and stable color", suite.testPeopleAvatarIdentity),
    ("calendar month grids, leap years and week starts", suite.testCalendarMonthGridAndWeekStart),
    ("calendar local dates and daylight saving", suite.testCalendarLocalDatesAndDaylightSaving),
    ("calendar chronological stable grouping", suite.testCalendarGroupingIsChronologicalAndStable),
    ("library import, search and project organization", suite.testLibraryImportSearchAndProjectOrganization),
    ("library pins persist and preserve meeting details", suite.testLibraryPinsPersistWithoutChangingMeetingDetails),
    ("library deletion removes files, search and queued work", suite.testLibraryDeletionRemovesFilesSearchAndQueue),
    ("library deletion rolls back failed Trash moves", suite.testLibraryDeletionRollsBackFailedTrashMove),
    ("library deletion handles audio-only and missing sources", suite.testLibraryDeletionHandlesAbsentSources),
    ("library deletion protects busy and replaced sources", suite.testLibraryDeletionProtectsBusyAndReplacedSources),
    ("library renames preserve identity and metadata", suite.testLibraryRenamesPreserveIdentityAndMetadata),
    ("library enrichment preserves edits and changed sources", suite.testLibraryEnrichmentRespectsEditsAndChangedSources),
    ("library conservative links and ignored files", suite.testLibraryConservativeLinkingAndIgnoredFiles),
    ("library ambiguous names and malformed text", suite.testLibraryAmbiguousStemsAndMalformedTextDoNotHideMeetings),
    ("library persistence and corrupt database protection", suite.testLibraryPersistenceAndCorruptDatabaseIsPreserved),
    ("open library editor preserves fresh AI fields", suite.testLibraryOpenEditorPreservesNewAIResults),
    ("summary structured request and privacy boundaries", suite.testSummaryRequestIsStructuredAndPrivate),
    ("summary evidence validation and error handling", suite.testSummaryEvidenceAndFailureHandling),
    ("summary evidence formatting and selective recovery", suite.testSummaryEvidenceFormattingAndSelectiveRecovery),
    ("manual audio import and transcription", suite.testManualImportPreservesOriginalAndAvoidsCollisions),
    ("continuous silence and quiet second-channel protection", suite.testSilenceGuardRequiresContinuousQuietInEveryChannel),
    ("recorded audio level, stereo and silent tail", suite.testRecordedAudioLevel),
    ("waveform silence, timing and stereo channels", suite.testWaveformPreservesSilenceTimingAndStereo),
    ("waveform WAV, MP3 and FLAC decoding preserves sources", suite.testWaveformReadsExistingFormatsWithoutChangingSources),
    ("waveform cancellation and invalid audio", suite.testWaveformCancellationAndInvalidAudio),
    ("capture health, stalled writes and session preflight", suite.testCaptureHealthAndPreflight),
    ("native AEC, double-talk, timeline and crash-safe WAV", suite.testNativeEchoCancellationAndRecovery),
    ("queue deduplication and path validation", suite.testQueueDeduplicatesAndRejectsOutsidePaths),
    ("renamed transcripts stay completed", suite.testRenamedTranscriptDoesNotRetranscribe),
    ("sequential processing and completion persistence", suite.testSequentialOutputAndCompletionSurviveStateRemoval),
    ("failure, manual retry and interrupted recovery", suite.testFailureExplicitRetryAndInterruptedRecovery),
    ("missing dependencies and bad audio preserve sources", suite.testMissingDependenciesAndBadAudioFailWithoutDeleting),
    ("worker lock excludes duplicate processes", suite.testWorkerLockExcludesAnotherWorker),
    ("updates require idle recorder and transcription worker", suite.testUpdateReadinessRequiresIdleLiveProcesses),
    ("recording controls during background transcription", suite.testRecordingControlsRemainUsableDuringTranscription),
    ("recovery ignores active and unstable recordings", suite.testRecoveryDefersActiveUnknownAndUnstableFiles),
    ("command acknowledgements, timeout and missing app", suite.testBridgeAcknowledgementTimeoutAndMissingApp),
    ("actual Audio Hijack JavaScript with mocked API", suite.testGeneratedJavaScriptUsesActualStateAndRejectsMissingSession),
    ("misplaced recording recovery and collision safety", suite.testMisplacedRecordingsAreRecoveredWhileIdle),
    ("literal process arguments and bounded timeout", suite.testProcessArgumentsAreLiteralAndTimeoutIsBounded),
    ("repetition quality gate and explicit retry", suite.testRepetitionSafeguard),
    ("partial and malformed transcripts", suite.testMalformedOutputsAreNotSuccessful),
    ("cancellation requeues and changed sources fail safely", suite.testCancellationRequeuesAndSourceChangesFailSafely)
]
for (name, test) in tests {
    let before = failures
    do { try suite.setUpWithError(); try test() } catch { failures += 1; print("FAIL \(name): \(error)") }
    try? suite.tearDownWithError()
    print("\(failures == before ? "PASS" : "FAIL") \(name)")
}
print("\(tests.count) test groups, \(failures) failures")
exit(failures == 0 ? 0 : 1)
