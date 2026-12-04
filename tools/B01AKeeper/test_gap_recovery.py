"""Native wiring contracts; runtime codec and gap tests live in XCTest."""
from pathlib import Path

ROOT=Path(__file__).parent

def source(name):
    return (ROOT/name).read_text(encoding='utf-8')

def test_continuous_pipeline_uses_timestamped_decoder_and_serial_gap_archive():
    text=source('Core/ContinuousRecordingPipeline.swift')
    assert 'decoder = try SirenTimelineDecoder(' in text
    assert 'self?.admitGap(startFrame:start,count:count)' in text
    assert 'self.archive.skipPCMFrames(startFrame:startFrame,count:count)' in text
    assert text.index('try self.archive.appendCompressed(bytes)') < text.index('try self.decoder.append(bytes)')
    assert 'archive.totalCompressedBytes * 16 == archive.pcmTimelineBytes' in text
    assert 'complete=false;reason="audio_gaps"' in text

def test_gap_keeps_capture_live_but_is_never_reported_as_complete():
    text=source('Sources/ContinuousOperations.swift')
    assert 's.continuousMissingFrames=progress.missingFrames' in text
    assert 'completion.reason != "audio_gaps"' in text
    assert '"audio_missing_frames":session.pipelineCompletion?.progress.missingFrames' in text
    assert 'progress.pcmBytes+progress.missingFrames*640' in text
    assert 'missingAudioFrames:continuousMissingFrames' in source('Sources/ContinuousPresentation.swift')

def test_unknown_diagnostics_and_unexplained_gaps_still_fail_closed():
    text=source('Core/SirenTimelineDecoder.swift')
    assert 'badSinceMetadataFrame<=3' in text
    assert 'recognizedBadPackets-missingFrames' in text
    assert 'stateQueue.asyncAfter(deadline:.now()+1' in text
    assert 's.fail(.diagnostic)' in text
    assert 'descriptor.checksum' in text
    assert 'onFrame(frame,index)' in text

def test_diagnostics_export_safe_gap_count_without_audio_payload():
    assert '"audio_missing_frames"' in source('Sources/AudioProbeRunner.swift')
    text=source('Core/ContinuousArchive.swift')
    assert 'snapshot("pcm_gap")' in text
    assert 'record["timelineCountsMatch"]' in text
    assert '"sourceStartFrame"' in text
    assert '"audio_gaps"' in text
