public class Thr {
    static int shared = 0;
    static final Object lock = new Object();
    static int increments = 1000;
    public static void main(String[] args) throws Exception {
        Thread t1 = new Thread(() -> {
            for (int i = 0; i < increments; i++) {
                synchronized (lock) { shared++; }
            }
        });
        Thread t2 = new Thread(() -> {
            for (int i = 0; i < increments; i++) {
                synchronized (lock) { shared++; }
            }
        });
        t1.start();
        t2.start();
        t1.join();
        t2.join();
        System.out.println("shared=" + shared);
        final Object queue = new Object();
        Thread consumer = new Thread(() -> {
            synchronized (queue) {
                try {
                    queue.wait();
                } catch (InterruptedException e) {
                    System.out.println("interrupted");
                }
                System.out.println("consumer woke");
            }
        });
        consumer.start();
        Thread.sleep(100);
        synchronized (queue) {
            queue.notify();
        }
        consumer.join();
        System.out.println("main done");
        Thread daemon = new Thread(() -> System.out.println("daemon running"));
        daemon.setDaemon(true);
        daemon.start();
        daemon.join(1000);
        System.out.println("isAlive after join: " + t1.isAlive());
        Thread sleeper = new Thread(() -> {
            long start = System.currentTimeMillis();
            try {
                Thread.sleep(50);
            } catch (InterruptedException e) { }
            System.out.println("slept: " + (System.currentTimeMillis() - start >= 50));
        });
        sleeper.start();
        sleeper.join();
    }
}
