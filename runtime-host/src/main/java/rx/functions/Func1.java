package rx.functions;

@FunctionalInterface
public interface Func1<T, R> {
    R call(T t);
}
