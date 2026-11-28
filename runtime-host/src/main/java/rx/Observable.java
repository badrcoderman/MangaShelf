package rx;

import java.util.concurrent.Callable;
import rx.functions.Action1;
import rx.functions.Func1;

/** Minimal clean-room RxJava 1.x surface for Tachiyomi 1.3-1.5 extension compatibility. */
public class Observable<T> {
    @FunctionalInterface
    public interface OnSubscribe<T> {
        void call(Subscriber<? super T> subscriber);
    }

    private final OnSubscribe<T> onSubscribe;

    protected Observable(OnSubscribe<T> onSubscribe) {
        this.onSubscribe = onSubscribe;
    }

    public static <T> Observable<T> create(OnSubscribe<T> onSubscribe) {
        return new Observable<>(onSubscribe);
    }

    public static <T> Observable<T> just(T value) {
        return new Observable<>(sub -> {
            if (!sub.isUnsubscribed()) {
                sub.onNext(value);
                sub.onCompleted();
            }
        });
    }

    public static <T> Observable<T> empty() {
        return new Observable<>(sub -> {
            if (!sub.isUnsubscribed()) sub.onCompleted();
        });
    }

    public static <T> Observable<T> error(Throwable throwable) {
        return new Observable<>(sub -> {
            if (!sub.isUnsubscribed()) sub.onError(throwable);
        });
    }

    public static <T> Observable<T> fromCallable(Callable<? extends T> func) {
        return new Observable<>(sub -> {
            try {
                T value = func.call();
                if (!sub.isUnsubscribed()) {
                    sub.onNext(value);
                    sub.onCompleted();
                }
            } catch (Throwable t) {
                if (!sub.isUnsubscribed()) sub.onError(t);
            }
        });
    }

    public static <T> Observable<T> defer(Callable<Observable<T>> factory) {
        return new Observable<>(sub -> {
            try {
                Observable<T> inner = factory.call();
                inner.subscribe(sub);
            } catch (Throwable t) {
                if (!sub.isUnsubscribed()) sub.onError(t);
            }
        });
    }

    public <R> Observable<R> map(Func1<? super T, ? extends R> func) {
        return new Observable<>(downstream -> subscribe(new Subscriber<T>() {
            @Override public void onNext(T value) {
                try { downstream.onNext(func.call(value)); }
                catch (Throwable t) { downstream.onError(t); }
            }
            @Override public void onError(Throwable e) { downstream.onError(e); }
            @Override public void onCompleted() { downstream.onCompleted(); }
        }));
    }

    public <R> Observable<R> flatMap(Func1<? super T, ? extends Observable<? extends R>> func) {
        return new Observable<>(downstream -> subscribe(new Subscriber<T>() {
            @Override public void onNext(T value) {
                try {
                    Observable<? extends R> inner = func.call(value);
                    inner.subscribe(new Subscriber<R>() {
                        @Override public void onNext(R r) { downstream.onNext(r); }
                        @Override public void onError(Throwable e) { downstream.onError(e); }
                        @Override public void onCompleted() {}
                    });
                } catch (Throwable t) { downstream.onError(t); }
            }
            @Override public void onError(Throwable e) { downstream.onError(e); }
            @Override public void onCompleted() { downstream.onCompleted(); }
        }));
    }

    public Observable<T> doOnNext(Action1<? super T> onNext) {
        return new Observable<>(downstream -> subscribe(new Subscriber<T>() {
            @Override public void onNext(T value) {
                try { onNext.call(value); downstream.onNext(value); }
                catch (Throwable t) { downstream.onError(t); }
            }
            @Override public void onError(Throwable e) { downstream.onError(e); }
            @Override public void onCompleted() { downstream.onCompleted(); }
        }));
    }

    public Observable<T> subscribeOn(Object scheduler) { return this; }
    public Observable<T> observeOn(Object scheduler) { return this; }

    public void subscribe(Subscriber<? super T> subscriber) {
        try { onSubscribe.call(subscriber); }
        catch (Throwable t) { subscriber.onError(t); }
    }

    public BlockingObservable<T> toBlocking() {
        return new BlockingObservable<>(this);
    }

    public Single<T> toSingle() {
        return Single.fromCallable(() -> toBlocking().first());
    }

    public static final class BlockingObservable<T> {
        private final Observable<T> source;
        BlockingObservable(Observable<T> source) { this.source = source; }

        @SuppressWarnings("unchecked")
        public T first() {
            final Object[] holder = new Object[1];
            final Throwable[] err = new Throwable[1];
            final boolean[] seen = new boolean[1];
            source.subscribe(new Subscriber<T>() {
                @Override public void onNext(T value) {
                    if (!seen[0]) { holder[0] = value; seen[0] = true; }
                }
                @Override public void onError(Throwable e) { err[0] = e; }
                @Override public void onCompleted() {}
            });
            if (err[0] != null) {
                if (err[0] instanceof RuntimeException) throw (RuntimeException) err[0];
                throw new RuntimeException(err[0]);
            }
            return (T) holder[0];
        }

        public T single() { return first(); }
        public T firstOrDefault(T fallback) {
            T val = first();
            return val != null ? val : fallback;
        }
    }
}
