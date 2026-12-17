public class Static {
    static int counter;
    static final String GREETING = "hi";
    static {
        System.out.println("clinit runs");
        counter = 10;
    }
    static class Base {
        static int baseInit = counter * 2;
    }
    interface WithDefault {
        int base();
        default int doubled() { return base() * 2; }
    }
    static class Impl implements WithDefault {
        public int base() { return 21; }
    }
    public static void main(String[] args) {
        System.out.println(GREETING + " " + counter + " " + Base.baseInit);
        WithDefault w = new Impl();
        System.out.println(w.base() + " " + w.doubled());
        System.out.println(Math.max(3, 7) + " " + Math.sqrt(16.0) + " " + Math.abs(-5));
        System.out.println(Integer.parseInt("123") + Integer.MAX_VALUE);
        System.out.println(Integer.toString(255, 16));
        System.out.println(Double.parseDouble("2.5") * 2);
        System.out.println(Boolean.parseBoolean("true"));
    }
}
