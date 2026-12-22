import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;
import java.util.concurrent.locks.ReentrantLock;

public class Juc {
    public static void main(String[] args) throws Exception {
        ConcurrentHashMap<String, Integer> m = new ConcurrentHashMap<>();
        m.put("a", 1);
        m.put("b", 2);
        System.out.println(m.get("a") + " " + m.size());
        m.putIfAbsent("a", 9);
        m.computeIfAbsent("c", k -> 3);
        System.out.println(m.get("a") + " " + m.get("c"));
        System.out.println(m.getOrDefault("z", -1));
        m.remove("b");
        System.out.println(m.containsKey("b") + " " + m.size());

        AtomicInteger ai = new AtomicInteger(5);
        System.out.println(ai.getAndIncrement());
        System.out.println(ai.incrementAndGet());
        System.out.println(ai.compareAndSet(7, 42));
        System.out.println(ai.get());
        AtomicLong al = new AtomicLong(1000000000L);
        al.addAndGet(1);
        System.out.println(al.get());
        AtomicBoolean ab = new AtomicBoolean(false);
        ab.set(true);
        System.out.println(ab.get());
        AtomicReference<String> ar = new AtomicReference<>("x");
        ar.set("y");
        System.out.println(ar.get());

        CountDownLatch latch = new CountDownLatch(1);
        latch.countDown();
        System.out.println(latch.getCount());
        latch.await();
        System.out.println("latched");

        CompletableFuture<Integer> cf = new CompletableFuture<>();
        cf.complete(10);
        System.out.println(cf.isDone());
        System.out.println(cf.join());
        CompletableFuture<String> f2 = CompletableFuture.supplyAsync(() -> "async-ok");
        System.out.println(f2.get());
        CompletableFuture<Integer> f3 = CompletableFuture.completedFuture(2).thenApply(v -> v * 21);
        System.out.println(f3.get());
        CompletableFuture<Integer> f4 = f3.thenCompose(v -> CompletableFuture.completedFuture(v + 1));
        System.out.println(f4.get());
        StringBuilder sb = new StringBuilder();
        CompletableFuture.completedFuture("w").thenAccept(sb::append);
        System.out.println(sb.toString());
        System.out.println(CompletableFuture.completedFuture(5).getNow(-1));

        TimeUnit.SECONDS.sleep(0);
        System.out.println(TimeUnit.SECONDS.toMillis(2));
        System.out.println(TimeUnit.MILLISECONDS.convert(2, TimeUnit.SECONDS));

        ReentrantLock lock = new ReentrantLock();
        lock.lock();
        System.out.println(lock.isHeldByCurrentThread());
        lock.unlock();
        System.out.println(lock.tryLock());
        lock.unlock();
    }
}
