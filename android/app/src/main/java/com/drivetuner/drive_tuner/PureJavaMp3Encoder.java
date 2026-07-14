package com.drivetuner.drive_tuner;

import java.util.Arrays;
import java.io.IOException;
import java.io.RandomAccessFile;

import de.sciss.jump3r.mp3.BitStream;
import de.sciss.jump3r.mp3.GainAnalysis;
import de.sciss.jump3r.mp3.ID3Tag;
import de.sciss.jump3r.mp3.Lame;
import de.sciss.jump3r.mp3.LameGlobalFlags;
import de.sciss.jump3r.mp3.MPEGMode;
import de.sciss.jump3r.mp3.Presets;
import de.sciss.jump3r.mp3.Quantize;
import de.sciss.jump3r.mp3.QuantizePVT;
import de.sciss.jump3r.mp3.Reservoir;
import de.sciss.jump3r.mp3.Takehiro;
import de.sciss.jump3r.mp3.VBRTag;
import de.sciss.jump3r.mp3.Version;
import de.sciss.jump3r.mpg.Common;
import de.sciss.jump3r.mpg.Interface;
import de.sciss.jump3r.mpg.MPGLib;

/**
 * Android-safe, primitive-PCM facade over the pure-Java Jump3r LAME port.
 *
 * <p>Jump3r's public low-level facade depends on desktop-only
 * {@code javax.sound.sampled}. This adapter intentionally talks to the encoder
 * core directly, so its API and runtime dependencies are suitable for Android.
 * Instances are independent and may be used by concurrent export jobs as long
 * as each instance remains confined to one worker thread.</p>
 */
public final class PureJavaMp3Encoder implements AutoCloseable {
    public static final int DEFAULT_QUALITY = 5;
    private static final int FLUSH_OVERHEAD_BYTES = 7_200;

    private final int channels;
    private final Lame lame;
    private final VBRTag vbrTag;
    private LameGlobalFlags flags;
    private int[] left = new int[0];
    private int[] right = new int[0];
    private boolean flushed;
    private boolean closed;

    public PureJavaMp3Encoder(int sampleRate, int channels, int bitrateKbps) {
        this(sampleRate, channels, bitrateKbps, DEFAULT_QUALITY);
    }

    public PureJavaMp3Encoder(
            int sampleRate,
            int channels,
            int bitrateKbps,
            int quality
    ) {
        if (sampleRate <= 0) {
            throw new IllegalArgumentException("sampleRate must be positive");
        }
        if (channels != 1 && channels != 2) {
            throw new IllegalArgumentException("Only mono and stereo PCM are supported");
        }
        if (bitrateKbps < 8 || bitrateKbps > 320) {
            throw new IllegalArgumentException("bitrateKbps must be between 8 and 320");
        }
        if (quality < 0 || quality > 9) {
            throw new IllegalArgumentException("quality must be between 0 and 9");
        }
        this.channels = channels;

        lame = new Lame();
        GainAnalysis gainAnalysis = new GainAnalysis();
        BitStream bitStream = new BitStream();
        Presets presets = new Presets();
        QuantizePVT quantizePvt = new QuantizePVT();
        Quantize quantize = new Quantize();
        vbrTag = new VBRTag();
        Version version = new Version();
        ID3Tag id3Tag = new ID3Tag();
        Reservoir reservoir = new Reservoir();
        Takehiro takehiro = new Takehiro();
        MPGLib mpg = new MPGLib();
        Interface mpgInterface = new Interface();
        Common common = new Common();

        // Keep this wiring in sync with Jump3r's reference LameEncoder. It is
        // dependency injection between the port's translated LAME modules.
        lame.setModules(
                gainAnalysis,
                bitStream,
                presets,
                quantizePvt,
                quantize,
                vbrTag,
                version,
                id3Tag,
                mpg
        );
        bitStream.setModules(gainAnalysis, mpg, version, vbrTag);
        id3Tag.setModules(bitStream, version);
        presets.setModules(lame);
        quantize.setModules(bitStream, reservoir, quantizePvt, takehiro);
        quantizePvt.setModules(takehiro, reservoir, lame.enc.psy);
        reservoir.setModules(bitStream);
        takehiro.setModules(quantizePvt);
        vbrTag.setModules(lame, bitStream, version);
        mpg.setModules(mpgInterface, common);
        mpgInterface.setModules(vbrTag, common);

        flags = lame.lame_init();
        if (flags == null) {
            throw new IllegalStateException("LAME initialization failed");
        }
        flags.num_channels = channels;
        flags.in_samplerate = sampleRate;
        flags.mode = channels == 1 ? MPEGMode.MONO : MPEGMode.JOINT_STEREO;
        flags.brate = bitrateKbps;
        flags.quality = quality;
        // Reserve a Xing/LAME frame. The file-backed renderer calls
        // finalizeVbrTag after flush so players receive encoder delay/padding
        // and exact duration information for gapless playback.
        flags.bWriteVbrTag = true;
        // Metadata is written by DriveTuner after encoding. Suppressing the
        // automatic tag avoids an empty leading ID3 block.
        flags.write_id3tag_automatic = false;
        flags.findReplayGain = false;

        int result = lame.lame_init_params(flags);
        if (result < 0) {
            close();
            throw new IllegalArgumentException(
                    "Parameters are not supported by the Java LAME encoder (" + result + ")"
            );
        }
    }

    /**
     * Conservative MP3 output capacity recommended by LAME for one PCM block.
     */
    public static int minimumOutputBufferSize(int frames) {
        if (frames < 0) {
            throw new IllegalArgumentException("frames must not be negative");
        }
        long size = (frames * 5L) / 4L + FLUSH_OVERHEAD_BYTES;
        return (int) Math.min(Integer.MAX_VALUE, size);
    }

    /**
     * Encodes interleaved signed 16-bit PCM.
     *
     * @return bytes written to {@code output}; zero is a valid result while an
     *     MP3 frame is being accumulated.
     */
    public int encodeInterleaved(
            short[] pcm,
            int offsetFrames,
            int frames,
            byte[] output
    ) {
        requireOpen();
        if (flushed) {
            throw new IllegalStateException("Encoder has already been flushed");
        }
        if (offsetFrames < 0 || frames < 0) {
            throw new IllegalArgumentException("PCM offset and frame count must not be negative");
        }
        long firstSample = (long) offsetFrames * channels;
        long sampleCount = (long) frames * channels;
        if (firstSample + sampleCount > pcm.length) {
            throw new IllegalArgumentException("PCM range exceeds the input buffer");
        }
        if (output.length < minimumOutputBufferSize(frames)) {
            throw new IllegalArgumentException("MP3 output buffer is too small");
        }
        ensurePcmCapacity(frames);

        int sample = (int) firstSample;
        if (channels == 1) {
            for (int frame = 0; frame < frames; frame++) {
                int value = pcm[sample++] << 16;
                left[frame] = value;
                right[frame] = value;
            }
        } else {
            for (int frame = 0; frame < frames; frame++) {
                left[frame] = pcm[sample++] << 16;
                right[frame] = pcm[sample++] << 16;
            }
        }

        int result = lame.lame_encode_buffer_int(
                flags,
                left,
                right,
                frames,
                output,
                0,
                output.length
        );
        if (result < 0) {
            throw new IllegalStateException("Java LAME encode failed (" + result + ")");
        }
        return result;
    }

    /** Finishes the MP3 stream and returns the number of bytes produced. */
    public int flush(byte[] output) {
        requireOpen();
        if (flushed) {
            return 0;
        }
        if (output.length < FLUSH_OVERHEAD_BYTES) {
            throw new IllegalArgumentException("MP3 flush buffer is too small");
        }
        int result = lame.lame_encode_flush(flags, output, 0, output.length);
        if (result < 0) {
            throw new IllegalStateException("Java LAME flush failed (" + result + ")");
        }
        flushed = true;
        return result;
    }

    /** Rewrites the reserved first frame with final Xing/LAME statistics. */
    public void finalizeVbrTag(RandomAccessFile output) throws IOException {
        requireOpen();
        if (!flushed) {
            throw new IllegalStateException("The encoder must be flushed before finalizing its tag");
        }
        // Jump3r's putVbrTag has an inverted ID3 signature check and seeks ten
        // bytes into tagless streams. Generate the completed reserved frame
        // directly and replace it at byte zero; DriveTuner prepends ID3 later.
        byte[] tagFrame = new byte[2_880];
        int frameSize = vbrTag.getLameTagFrame(flags, tagFrame);
        if (frameSize <= 0 || frameSize > tagFrame.length || frameSize > output.length()) {
            throw new IOException("Could not generate the final Xing/LAME frame");
        }
        output.seek(0);
        output.write(tagFrame, 0, frameSize);
    }

    @Override
    public void close() {
        if (closed) {
            return;
        }
        closed = true;
        if (flags != null) {
            lame.lame_close(flags);
            flags = null;
        }
        // Do not retain potentially large PCM work buffers after cancellation.
        Arrays.fill(left, 0);
        Arrays.fill(right, 0);
        left = new int[0];
        right = new int[0];
    }

    private void ensurePcmCapacity(int frames) {
        if (left.length >= frames) {
            return;
        }
        left = new int[frames];
        right = new int[frames];
    }

    private void requireOpen() {
        if (closed || flags == null) {
            throw new IllegalStateException("Encoder is closed");
        }
    }
}
