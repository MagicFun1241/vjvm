import java.util.function.*;
public class Lam {
    static int apply(int x, IntUnaryOperator f) { return f.applyAsInt(x); }
    public static void main(String[] args) {
        IntUnaryOperator square = n -> n * n;
        System.out.println(apply(7, square));
        Supplier<String> greet = () -> "hello lambda";
        System.out.println(greet.get());
        Function<String, Integer> len = String::length;
        System.out.println(len.apply("methodref"));
        Function<String, Integer> lenCap = s -> s.length() + greet.get().length();
        System.out.println(lenCap.apply("abc"));
        IntBinaryOperator add = (a, b) -> a + b;
        System.out.println(add.applyAsInt(20, 22));
        Supplier<Lam> ctor = Lam::new;
        System.out.println(ctor.get() != null);
        Runnable r = () -> System.out.println("runnable ran");
        r.run();
    }
}
