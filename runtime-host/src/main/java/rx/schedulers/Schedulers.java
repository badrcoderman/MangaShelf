package rx.schedulers;

public final class Schedulers {
    private static final Object INSTANCE = new Object();
    private Schedulers() {}
    public static Object io() { return INSTANCE; }
    public static Object computation() { return INSTANCE; }
    public static Object immediate() { return INSTANCE; }
    public static Object newThread() { return INSTANCE; }
}
