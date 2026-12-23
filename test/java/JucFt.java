import java.util.concurrent.CancellationException;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.FutureTask;

public class JucFt {
    public static void main(String[] args) throws Exception {
        // run on a real thread, get joins
        FutureTask<String> ft = new FutureTask<>(() -> "callable-ok");
        Thread t = new Thread(ft);
        t.start();
        System.out.println(ft.get());
        t.join();
        ft.run(); // second run is a no-op
        System.out.println(ft.get());
        System.out.println(ft.isDone() + " " + ft.isCancelled());

        // Runnable + fixed result form
        FutureTask<Integer> rt = new FutureTask<>(() -> {
        }, 42);
        rt.run();
        System.out.println(rt.get());

        // cancel before run
        FutureTask<Integer> cx = new FutureTask<>(() -> 1);
        System.out.println(cx.cancel(true));
        System.out.println(cx.isCancelled());
        try {
            cx.get();
            System.out.println("no-exc");
        } catch (CancellationException e) {
            System.out.println("cancelled-exc");
        }

        // failure propagates as ExecutionException
        FutureTask<Integer> boom = new FutureTask<>(() -> {
            throw new ArithmeticException("div");
        });
        boom.run();
        try {
            boom.get();
            System.out.println("no-exc2");
        } catch (ExecutionException e) {
            System.out.println("wrapped");
        }
    }
}
