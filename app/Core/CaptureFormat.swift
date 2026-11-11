import AVFoundation

/// Hardware microphone arrays can expose three or more channels. AVAudioFormat's
/// channel-count-only initializers reject these unless a layout is supplied.
/// Discrete channels preserve hardware order without inventing speaker positions.
public enum CaptureFormat {
    public static func pcm(_ description: AudioStreamBasicDescription) -> AVAudioFormat? {
        var description = description
        guard description.mFormatID == kAudioFormatLinearPCM,
              description.mSampleRate.isFinite, (8000...192000).contains(description.mSampleRate),
              (1...64).contains(description.mChannelsPerFrame), description.mBytesPerFrame > 0 else { return nil }
        if description.mChannelsPerFrame <= 2 { return AVAudioFormat(streamDescription: &description) }
        guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | description.mChannelsPerFrame) else { return nil }
        return AVAudioFormat(streamDescription: &description, channelLayout: layout)
    }
    public static func planarFloat(matching format: AVAudioFormat) -> AVAudioFormat? {
        if format.channelCount <= 2 {
            return AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: format.channelCount)
        }
        guard let layout = format.channelLayout else { return nil }
        return AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channelLayout: layout)
    }
}
