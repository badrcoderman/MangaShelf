package mangashelf.bridgefixture;

import java.nio.charset.StandardCharsets;
import java.util.concurrent.atomic.AtomicInteger;
import org.tachiyomi.NativeChannel;
import org.tachiyomi.NativeNet;

/** Project-owned deterministic bridge fixture. It never loads an extension. */
public final class BridgeFixture {
    private static final AtomicInteger calls = new AtomicInteger();
    private static volatile boolean entered;
    private static volatile boolean released;

    public static final class NativeBodyBuffer {
        private final byte[] bytes;
        public NativeBodyBuffer(byte[] bytes) { this.bytes = bytes; }
        public long size() { return bytes.length; }
        public byte[] readByteArray() { return bytes; }
    }

    public static final class BrokenInitializer {
        static {
            if (System.nanoTime() != Long.MIN_VALUE) throw new IllegalStateException("expected initializer failure");
        }
        public static String dispatch(String action, String payload) { return payload; }
    }

    public static String dispatch(String action, String payload) throws Exception {
        if (action.equals("calls")) return Integer.toString(calls.get());
        if (action.equals("entered")) return Boolean.toString(entered);
        if (action.equals("release")) { released = true; return "released"; }
        calls.incrementAndGet();
        switch (action) {
            case "tmpdir": return System.getProperty("java.io.tmpdir");
            case "library_path": return System.getProperty("java.library.path");
            case "temporary_file": {
                java.nio.file.Path file = java.nio.file.Files.createTempFile("ملف📚-", ".txt");
                try { return file.getParent().toString(); }
                finally { java.nio.file.Files.delete(file); }
            }
            case "large": return "x".repeat(100_000) + "العربية📚";
            case "oversize": return "x".repeat(16 * 1024 * 1024 + 1);
            case "throw": throw new IllegalStateException("project-owned expected failure");
            case "null": return null;
            case "nul": return "a\u0000b";
            case "nativenet": {
                byte[] meta = payload.getBytes(StandardCharsets.UTF_8);
                byte[][] resp = NativeNet.call_utf8(meta, new NativeBodyBuffer(new byte[] {1, 2, 3, 4}));
                if (resp == null || resp.length != 2) return "null-frame";
                NativeChannel.call_utf8("nativenet.done".getBytes(StandardCharsets.UTF_8), "العربية📚".getBytes(StandardCharsets.UTF_8));
                return new String(resp[0], StandardCharsets.UTF_8) + "|" + new String(resp[1], StandardCharsets.UTF_8);
            }
            case "blocked":
                entered = true;
                while (!released) Thread.sleep(1);
                return "finished";
            default: return payload;
        }
    }
}
