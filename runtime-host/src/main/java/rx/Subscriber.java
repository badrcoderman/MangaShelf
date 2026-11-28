package rx;

public abstract class Subscriber<T> {
    private volatile boolean unsubscribed;
    public void unsubscribe() { unsubscribed = true; }
    public boolean isUnsubscribed() { return unsubscribed; }
    public abstract void onNext(T value);
    public abstract void onError(Throwable e);
    public abstract void onCompleted();
}
