package rx;

import java.util.concurrent.Callable;

public final class Single<T> {
    private final Observable<T> backing;
    private Single(Observable<T> backing) { this.backing = backing; }

    public static <T> Single<T> just(T value) { return new Single<>(Observable.just(value)); }
    public static <T> Single<T> fromCallable(Callable<? extends T> callable) {
        return new Single<>(Observable.fromCallable(callable));
    }
    public Observable<T> toObservable() { return backing; }
    public T awaitValue() { return backing.toBlocking().first(); }
}
