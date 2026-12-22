/** Small static-method fixture for the Go C-ABI tests. */
public class Capi {
    public static int add(int a, int b) {
        return a + b;
    }

    public static String greet(String name) {
        return "hi " + name;
    }

    public static double half(double x) {
        return x / 2.0;
    }

    public static void exitNow(int code) {
        System.exit(code);
    }

    public static void boom() {
        throw new IllegalStateException("capi boom");
    }

    public static void main(String[] args) {
        if (args.length > 0 && args[0].startsWith("exit:")) {
            System.exit(Integer.parseInt(args[0].substring(5)));
        }
    }
}
