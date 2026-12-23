import java.util.concurrent.ForkJoinPool;
import java.util.concurrent.ForkJoinTask;
import java.util.concurrent.RecursiveAction;
import java.util.concurrent.RecursiveTask;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

public class JucFj {
    static class Sum extends RecursiveTask<Long> {
        final int lo;
        final int hi;

        Sum(int lo, int hi) {
            this.lo = lo;
            this.hi = hi;
        }

        protected Long compute() {
            if (hi - lo <= 10) {
                long s = 0;
                for (int i = lo; i < hi; i++) {
                    s += i;
                }
                return s;
            }
            int mid = (lo + hi) / 2;
            Sum left = new Sum(lo, mid);
            Sum right = new Sum(mid, hi);
            left.fork();
            long r = right.compute();
            return r + left.join();
        }
    }

    public static void main(String[] args) throws Exception {
        // fork/join over the common pool via invoke (inline root)
        long total = new Sum(0, 1000).invoke();
        System.out.println(total);

        // explicit pool submit
        ForkJoinPool pool = new ForkJoinPool(2);
        ForkJoinTask<Long> f = pool.submit(new Sum(0, 500));
        System.out.println(f.get());

        // RecursiveAction hits across fork/join
        AtomicInteger hits = new AtomicInteger(0);
        ForkJoinTask<?> root = pool.submit(new RecursiveAction() {
            protected void compute() {
                hits.incrementAndGet();
            }
        });
        root.get();
        RecursiveAction[] more = new RecursiveAction[3];
        for (int i = 0; i < 3; i++) {
            more[i] = new RecursiveAction() {
                protected void compute() {
                    hits.incrementAndGet();
                }
            };
            more[i].fork();
        }
        for (int i = 0; i < 3; i++) {
            more[i].join();
        }
        System.out.println("hits=" + hits.get());

        pool.shutdown();
        System.out.println(pool.awaitTermination(5, TimeUnit.SECONDS));
        System.out.println(pool.isTerminated());
    }
}
