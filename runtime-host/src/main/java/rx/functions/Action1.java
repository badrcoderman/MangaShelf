package rx.functions;

@FunctionalInterface
public interface Action1<T> {
    void call(T t);
}
