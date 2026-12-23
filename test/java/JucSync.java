import java.util.concurrent.CountDownLatch;
import java.util.concurrent.CyclicBarrier;
import java.util.concurrent.Exchanger;
import java.util.concurrent.Semaphore;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.locks.ReentrantReadWriteLock;

public class JucSync {
    public static void main(String[] args) throws Exception {
        // Semaphore: 4 threads, 1 permit each, counting hits
        Semaphore sem = new Semaphore(1);
        AtomicInteger hits = new AtomicInteger(0);
        CountDownLatch done = new CountDownLatch(4);
        for (int i = 0; i < 4; i++) {
            new Thread(() -> {
                try {
                    sem.acquire();
                    hits.incrementAndGet();
                    sem.release();
                } catch (InterruptedException e) {
                }
                done.countDown();
            }).start();
        }
        done.await();
        System.out.println("hits=" + hits.get());

        // tryAcquire / availablePermits
        Semaphore s2 = new Semaphore(1);
        System.out.println(s2.tryAcquire() + " " + s2.tryAcquire());
        s2.release();
        System.out.println(s2.availablePermits());

        // CyclicBarrier 3-party with barrier action
        CyclicBarrier bar = new CyclicBarrier(3, () -> System.out.println("barrier-action"));
        CountDownLatch b3 = new CountDownLatch(3);
        for (int i = 0; i < 3; i++) {
            new Thread(() -> {
                try {
                    bar.await();
                } catch (Exception e) {
                }
                b3.countDown();
            }).start();
        }
        b3.await();
        System.out.println("parties=" + bar.getParties());

        // Exchanger pair (sorted output: arrival order is nondeterministic)
        Exchanger<String> ex = new Exchanger<>();
        String[] got = new String[2];
        CountDownLatch xdone = new CountDownLatch(2);
        new Thread(() -> {
            try {
                got[0] = ex.exchange("A");
            } catch (Exception e) {
            }
            xdone.countDown();
        }).start();
        new Thread(() -> {
            try {
                got[1] = ex.exchange("B");
            } catch (Exception e) {
            }
            xdone.countDown();
        }).start();
        xdone.await();
        String both = got[0] + got[1];
        System.out.println(both.contains("A") && both.contains("B") ? "AB" : both);

        // ReentrantReadWriteLock: shared reads then exclusive write
        ReentrantReadWriteLock rw = new ReentrantReadWriteLock();
        ReentrantReadWriteLock.ReadLock rl = rw.readLock();
        ReentrantReadWriteLock.WriteLock wl = rw.writeLock();
        AtomicInteger readHits = new AtomicInteger(0);
        CountDownLatch rdone = new CountDownLatch(2);
        for (int i = 0; i < 2; i++) {
            new Thread(() -> {
                rl.lock();
                readHits.incrementAndGet();
                rl.unlock();
                rdone.countDown();
            }).start();
        }
        rdone.await();
        wl.lock();
        wl.unlock();
        System.out.println("reads=" + readHits.get());
        System.out.println(rw.isWriteLocked() + " " + rw.getReadLockCount());
    }
}
