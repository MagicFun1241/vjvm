import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CopyOnWriteArraySet;
import java.util.concurrent.ThreadLocalRandom;
import java.util.concurrent.atomic.AtomicIntegerArray;
import java.util.concurrent.atomic.AtomicIntegerFieldUpdater;
import java.util.concurrent.atomic.AtomicMarkableReference;
import java.util.concurrent.atomic.LongAccumulator;
import java.util.concurrent.atomic.LongAdder;

public class JucColl {
    static class Holder {
        volatile int counter = 0;
    }

    public static void main(String[] args) throws Exception {
        // CopyOnWriteArrayList: iteration sees a snapshot
        CopyOnWriteArrayList<String> cow = new CopyOnWriteArrayList<>();
        cow.add("a");
        cow.add("b");
        cow.add("c");
        java.util.Iterator<String> it = cow.iterator();
        cow.add("d");
        int n = 0;
        while (it.hasNext()) {
            it.next();
            n++;
        }
        System.out.println(n + " " + cow.size());

        // CopyOnWriteArraySet add semantics
        CopyOnWriteArraySet<Integer> cs = new CopyOnWriteArraySet<>();
        System.out.println(cs.add(1) + " " + cs.add(1) + " " + cs.size());

        // ConcurrentLinkedQueue
        ConcurrentLinkedQueue<Integer> clq = new ConcurrentLinkedQueue<>();
        clq.add(1);
        clq.offer(2);
        System.out.println(clq.poll() + "" + clq.peek() + "" + clq.poll() + " " + clq.isEmpty());

        // LongAdder
        LongAdder la = new LongAdder();
        la.increment();
        la.add(5);
        la.increment();
        System.out.println(la.sum());

        // LongAccumulator product
        LongAccumulator acc = new LongAccumulator((x, y) -> x * y, 2);
        acc.accumulate(3);
        acc.accumulate(5);
        System.out.println(acc.get());

        // AtomicIntegerArray
        AtomicIntegerArray aia = new AtomicIntegerArray(3);
        aia.set(0, 10);
        aia.incrementAndGet(1);
        System.out.println(aia.get(0) + " " + aia.get(1) + " " + aia.length());

        // AtomicIntegerFieldUpdater over a volatile field
        Holder h = new Holder();
        AtomicIntegerFieldUpdater<Holder> up = AtomicIntegerFieldUpdater.newUpdater(Holder.class, "counter");
        up.set(h, 5);
        up.incrementAndGet(h);
        System.out.println(up.get(h));

        // AtomicMarkableReference
        AtomicMarkableReference<String> amr = new AtomicMarkableReference<>("v0", false);
        System.out.println(amr.compareAndSet("v0", "v1", false, true) + " " + amr.getReference() + " " + amr.isMarked());

        // ThreadLocalRandom ranges (values nondeterministic; ranges are not)
        ThreadLocalRandom t = ThreadLocalRandom.current();
        int x = t.nextInt(100);
        int y = t.nextInt(10, 20);
        System.out.println((x >= 0 && x < 100) + " " + (y >= 10 && y < 20));
        System.out.println(t.nextDouble() >= 0.0 && t.nextDouble() < 1.0);
    }
}
