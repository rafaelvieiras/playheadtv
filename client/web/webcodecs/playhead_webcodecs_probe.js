// Runtime WebCodecs probe used by the client when it reports its capabilities.
// Each helper answers whether the browser's own codec registry accepts a
// representative configuration; a missing API resolves to false, never throws.
(function () {
  const hasVideo = typeof VideoDecoder !== 'undefined' && typeof VideoEncoder !== 'undefined';
  const hasAudio = typeof AudioDecoder !== 'undefined' && typeof AudioEncoder !== 'undefined';

  async function videoSupported(codec, width, height, encode) {
    if (!hasVideo || !codec) return false;
    try {
      if (encode) {
        const result = await VideoEncoder.isConfigSupported({
          codec,
          width,
          height,
          bitrate: 2500000,
          framerate: 30,
        });
        return Boolean(result && result.supported);
      }
      const result = await VideoDecoder.isConfigSupported({
        codec,
        codedWidth: width,
        codedHeight: height,
      });
      return Boolean(result && result.supported);
    } catch (_) {
      return false;
    }
  }

  async function audioSupported(codec, sampleRate, channels, encode) {
    if (!hasAudio || !codec) return false;
    try {
      if (encode) {
        const result = await AudioEncoder.isConfigSupported({
          codec,
          sampleRate,
          numberOfChannels: channels,
          bitrate: 96000,
        });
        return Boolean(result && result.supported);
      }
      const result = await AudioDecoder.isConfigSupported({
        codec,
        sampleRate,
        numberOfChannels: channels,
      });
      return Boolean(result && result.supported);
    } catch (_) {
      return false;
    }
  }

  window.playheadWebCodecsProbeAvailable = hasVideo || hasAudio;
  window.playheadWebCodecsCanDecodeVideo = function (codec, width, height) {
    return videoSupported(codec, width, height, false);
  };
  window.playheadWebCodecsCanEncodeVideo = function (codec, width, height) {
    return videoSupported(codec, width, height, true);
  };
  window.playheadWebCodecsCanDecodeAudio = function (codec, sampleRate, channels) {
    return audioSupported(codec, sampleRate, channels, false);
  };
  window.playheadWebCodecsCanEncodeAudio = function (codec, sampleRate, channels) {
    return audioSupported(codec, sampleRate, channels, true);
  };
})();
