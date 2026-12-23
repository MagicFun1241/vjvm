import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ThreadFactory;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

public class JucEx {
    public static void main(String[] args) throws Exception {
        // fixed pool: execute 20 tasks, await termination
        ExecutorService pool = Executors.newFixedThreadPool(2);
        AtomicInteger counter = new AtomicInteger(0);
        for (int i = 0; i < 20; i++) {
            pool.execute(() -> counter.incrementAndGet());
        }
        pool.shutdown();
        System.out.println(pool.awaitTermination(5, TimeUnit.SECONDS));
        System.out.println(counter.get());

        // submit Callable and Runnable-with-result
        ExecutorService p2 = Executors.newSingleThreadExecutor();
        Future<String> f = p2.submit(() -> "submitted");
        System.out.println(f.get());
        Future<Integer> f2 = p2.submit(() -> {
        }, 7);
        System.out.println(f2.get());
        p2.shutdown();

        // invokeAll
        ExecutorService p3 = Executors.newFixedThreadPool(3);
        List<Callable<Integer>> tasks = new ArrayList<>();
        tasks.add(() -> 1);
        tasks.add(() -> 2);
        tasks.add(() -> 3);
        List<Future<Integer>> all = p3.invokeAll(tasks);
        int sum = 0;
        for (Future<Integer> fu : all) {
            sum += fu.get();
        }
        System.out.println(sum);
        p3.shutdown();

        // scheduled one-shot
        ScheduledExecutorService sp = Executors.newSingleThreadScheduledExecutor();
        ScheduledFuture<Integer> sf = sp.schedule(() -> 21 * 2, 0, TimeUnit.MILLISECONDS);
        System.out.println(sf.get());
        sp.shutdown();

        // isShutdown/isTerminated
        System.out.println(pool.isShutdown() + " " + pool.isTerminated());

        // ThreadFactory
        ThreadFactory tf = Executors.defaultThreadFactory();
        Thread t = tf.newThread(() -> System.out.println("from-factory"));
        t.start();
        t.join();
    }
}
