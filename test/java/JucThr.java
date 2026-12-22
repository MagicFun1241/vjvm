import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.locks.ReentrantLock;

public class JucThr {
    public static void main(String[] args) throws Exception {
        ConcurrentHashMap<Integer, Integer> m = new ConcurrentHashMap<>();
        AtomicInteger inserted = new AtomicInteger(0);
        CountDownLatch ready = new CountDownLatch(2);
        CountDownLatch go = new CountDownLatch(1);
        ReentrantLock out = new ReentrantLock();
        StringBuilder log = new StringBuilder();
        Runnable worker = () -> {
            for (int i = 0; i < 50; i++) {
                m.put(i, i * 2);
                inserted.incrementAndGet();
            }
            ready.countDown();
            try {
                go.await();
            } catch (InterruptedException e) {
                return;
            }
            out.lock();
            try {
                log.append("w").append(inserted.get()).append(";");
            } finally {
                out.unlock();
            }
        };
        Thread t1 = new Thread(worker);
        Thread t2 = new Thread(worker);
        t1.start();
        t2.start();
        ready.await();
        System.out.println("inserted=" + inserted.get());
        System.out.println("size=" + m.size());
        go.countDown();
        t1.join();
        t2.join();
        System.out.println(log.toString());
    }
}
