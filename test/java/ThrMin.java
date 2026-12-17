public class ThrMin {
    public static void main(String[] args) throws Exception {
        Thread t = new Thread(() -> System.out.println("from thread"));
        t.start();
        t.join();
        System.out.println("joined");
    }
}
