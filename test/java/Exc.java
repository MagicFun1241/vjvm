public class Exc {
    static int attempts = 0;
    public static void main(String[] args) {
        try {
            int x = 5 / 0;
            System.out.println("never");
        } catch (ArithmeticException e) {
            System.out.println("caught: " + e.getMessage());
        } finally {
            System.out.println("finally1");
        }
        try {
            throw new IllegalStateException("custom message");
        } catch (RuntimeException e) {
            System.out.println(e.getMessage());
            System.out.println(e.toString());
        }
        System.out.println(div(10, 0));
    }
    static int div(int a, int b) {
        attempts++;
        try {
            return a / b;
        } finally {
            System.out.println("finally2 attempts=" + attempts);
        }
    }
}
