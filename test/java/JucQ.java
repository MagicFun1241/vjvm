import java.util.PriorityQueue;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.LinkedBlockingDeque;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.PriorityBlockingQueue;
import java.util.concurrent.SynchronousQueue;
import java.util.concurrent.locks.LockSupport;

public class JucQ {
    public static void main(String[] args) throws Exception {
        // LinkedBlockingQueue producer/consumer
        LinkedBlockingQueue<Integer> lbq = new LinkedBlockingQueue<>();
        CountDownLatch produced = new CountDownLatch(5);
        Thread prod = new Thread(() -> {
            for (int i = 1; i <= 5; i++) {
                try {
                    lbq.put(i);
                    produced.countDown();
                } catch (InterruptedException e) {
                    return;
                }
            }
        });
        prod.start();
        produced.await();
        prod.join();
        StringBuilder sb = new StringBuilder();
        while (!lbq.isEmpty()) {
            sb.append(lbq.poll()).append(",");
        }
        System.out.println(sb.toString());

        // take blocks across threads
        LinkedBlockingQueue<String> lbq2 = new LinkedBlockingQueue<>();
        CountDownLatch taken = new CountDownLatch(1);
        Thread consumer = new Thread(() -> {
            try {
                if (lbq2.take().equals("hello")) {
                    taken.countDown();
                }
            } catch (InterruptedException e) {
            }
        });
        consumer.start();
        lbq2.put("hello");
        taken.await();
        consumer.join();
        System.out.println("taken-ok");

        // ArrayBlockingQueue capacity semantics
        ArrayBlockingQueue<Integer> abq = new ArrayBlockingQueue<>(2);
        System.out.println(abq.offer(1) + " " + abq.offer(2) + " " + abq.offer(3));
        System.out.println(abq.poll() + " " + abq.size() + " " + abq.remainingCapacity());

        // SynchronousQueue handoff (put blocks until the taker consumes)
        SynchronousQueue<String> sq = new SynchronousQueue<>();
        CountDownLatch got = new CountDownLatch(1);
        String[] slot = new String[1];
        Thread taker = new Thread(() -> {
            try {
                slot[0] = sq.take();
                got.countDown();
            } catch (InterruptedException e) {
            }
        });
        taker.start();
        sq.put("handoff");
        got.await();
        taker.join();
        System.out.println(slot[0]);

        // PriorityBlockingQueue natural ordering
        PriorityBlockingQueue<Integer> pbq = new PriorityBlockingQueue<>();
        pbq.add(3);
        pbq.add(1);
        pbq.add(2);
        System.out.println("" + pbq.poll() + pbq.poll() + pbq.poll());

        // PriorityQueue with reverse comparator
        PriorityQueue<Integer> pq = new PriorityQueue<>((x, y) -> y - x);
        pq.add(1);
        pq.add(5);
        pq.add(3);
        System.out.println("" + pq.poll() + pq.poll() + pq.poll());

        // LinkedBlockingDeque both ends
        LinkedBlockingDeque<Integer> dq = new LinkedBlockingDeque<>(3);
        dq.addFirst(1);
        dq.addLast(2);
        dq.addFirst(0);
        System.out.println("" + dq.pollFirst() + dq.pollLast() + dq.size());

        // LockSupport: self-unpark credits the permit before park
        LockSupport.unpark(Thread.currentThread());
        LockSupport.park();
        System.out.println("park-ok");
    }
}
