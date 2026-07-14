package com.drivetuner.drive_tuner;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.RandomAccessFile;
import java.nio.file.Files;

import org.junit.Test;

import de.sciss.jump3r.mp3.VBRTag;
import de.sciss.jump3r.mp3.VBRTagData;

public final class PureJavaMp3EncoderTest {
    @Test
    public void encodesStreamingStereoPcmToMp3Frames() throws Exception {
        int sampleRate = 44_100;
        int frames = sampleRate;
        short[] pcm = new short[frames * 2];
        for (int frame = 0; frame < frames; frame++) {
            short value = (short) (Math.sin(frame * Math.PI * 2 * 440 / sampleRate) * 12_000);
            pcm[frame * 2] = value;
            pcm[frame * 2 + 1] = value;
        }

        ByteArrayOutputStream mp3 = new ByteArrayOutputStream();
        int blockFrames = 8_192;
        byte[] output = new byte[PureJavaMp3Encoder.minimumOutputBufferSize(blockFrames)];
        try (PureJavaMp3Encoder encoder = new PureJavaMp3Encoder(sampleRate, 2, 192)) {
            for (int offset = 0; offset < frames; offset += blockFrames) {
                int count = Math.min(blockFrames, frames - offset);
                int written = encoder.encodeInterleaved(pcm, offset, count, output);
                mp3.write(output, 0, written);
            }
            int written = encoder.flush(output);
            mp3.write(output, 0, written);
        }

        byte[] bytes = mp3.toByteArray();
        assertTrue("one second MP3 should contain encoded audio", bytes.length > 20_000);
        assertEquals(0xff, bytes[0] & 0xff);
        assertEquals(0xe0, bytes[1] & 0xe0);
    }

    @Test
    public void validatesPrimitiveFormatAndLifecycle() {
        assertThrows(
                IllegalArgumentException.class,
                () -> new PureJavaMp3Encoder(44_100, 3, 192)
        );
        PureJavaMp3Encoder encoder = new PureJavaMp3Encoder(22_050, 1, 128);
        encoder.close();
        encoder.close();
        assertThrows(
                IllegalStateException.class,
                () -> encoder.encodeInterleaved(
                        new short[1],
                        0,
                        1,
                        new byte[PureJavaMp3Encoder.minimumOutputBufferSize(1)]
                )
        );
    }

    @Test
    public void finalizesGaplessXingLameFrame() throws Exception {
        int sampleRate = 44_100;
        short[] pcm = new short[sampleRate * 2];
        byte[] output = new byte[PureJavaMp3Encoder.minimumOutputBufferSize(sampleRate)];
        File file = File.createTempFile("drivetuner-gapless", ".mp3");
        try {
            try (PureJavaMp3Encoder encoder = new PureJavaMp3Encoder(sampleRate, 2, 192)) {
                try (FileOutputStream stream = new FileOutputStream(file)) {
                    int written = encoder.encodeInterleaved(pcm, 0, sampleRate, output);
                    stream.write(output, 0, written);
                    written = encoder.flush(output);
                    stream.write(output, 0, written);
                }
                try (RandomAccessFile randomAccess = new RandomAccessFile(file, "rw")) {
                    encoder.finalizeVbrTag(randomAccess);
                }
            }

            byte[] encoded = Files.readAllBytes(file.toPath());
            assertTrue(containsAscii(encoded, "Info") || containsAscii(encoded, "Xing"));
            VBRTagData tag = new VBRTag().getVbrTag(encoded);
            assertTrue(tag != null && tag.frames > 0);
            assertTrue(tag.encDelay > 0);
            assertTrue(tag.encPadding > 0);
        } finally {
            file.delete();
        }
    }

    private static boolean containsAscii(byte[] bytes, String value) {
        byte[] needle = value.getBytes(java.nio.charset.StandardCharsets.US_ASCII);
        for (int offset = 0; offset <= bytes.length - needle.length; offset++) {
            int index = 0;
            while (index < needle.length && bytes[offset + index] == needle[index]) {
                index++;
            }
            if (index == needle.length) return true;
        }
        return false;
    }
}
