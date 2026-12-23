import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionStage;
import java.util.concurrent.Executor;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;

public class JucCf {
    public static void main(String[] args) throws Exception {
        // thenCombine
        CompletableFuture<Integer> a = CompletableFuture.completedFuture(3);
        CompletableFuture<Integer> b = CompletableFuture.completedFuture(4);
        System.out.println(a.thenCombine(b, (x, y) -> x * y).get());

        // thenAcceptBoth
        StringBuilder sb = new StringBuilder();
        a.thenAcceptBoth(b, (x, y) -> sb.append(x).append(":").append(y));
        System.out.println(sb.toString());

        // runAfterBoth with an async source
        CompletableFuture<String> s1 = CompletableFuture.completedFuture("one");
        CompletableFuture<String> s2 = CompletableFuture.supplyAsync(() -> "two");
        StringBuilder log = new StringBuilder();
        CompletableFuture<Void> both = s1.runAfterBoth(s2, () -> log.append("both"));
        both.get();
        System.out.println(log.toString());

        // applyToEither
        CompletableFuture<String> fast = CompletableFuture.completedFuture("fast");
        CompletableFuture<String> never = new CompletableFuture<>();
        System.out.println(fast.applyToEither(never, v -> v + "!").get());

        // handle normal + exceptional
        System.out.println(CompletableFuture.completedFuture(10).handle((v, t) -> v + 1).get());
        CompletableFuture<Integer> bad = new CompletableFuture<>();
        bad.completeExceptionally(new IllegalStateException("boom"));
        System.out.println(bad.handle((v, t) -> t.getMessage()).get());

        // exceptionally
        System.out.println(bad.exceptionally(t -> 99).get());
        System.out.println(CompletableFuture.completedFuture(7).exceptionally(t -> -1).get());

        // allOf / anyOf
        CompletableFuture<Void> all = CompletableFuture.allOf(
            CompletableFuture.completedFuture(1),
            CompletableFuture.completedFuture(2),
            CompletableFuture.completedFuture(3));
        all.get();
        System.out.println("allDone");
        CompletableFuture<Object> never2 = new CompletableFuture<>();
        CompletableFuture<Object> any = CompletableFuture.anyOf(
            never2, CompletableFuture.completedFuture("winner"));
        System.out.println(any.get());

        // completeOnTimeout
        CompletableFuture<String> slowc = new CompletableFuture<>();
        System.out.println(slowc.completeOnTimeout("fallback", 30, TimeUnit.MILLISECONDS).get());

        // orTimeout on an already-complete future is a no-op
        CompletableFuture<Integer> done = CompletableFuture.completedFuture(5);
        done.orTimeout(200, TimeUnit.MILLISECONDS);
        System.out.println(done.get());

        // FutureTask round-trip
        FutureTask<Integer> ft = new FutureTask<>(() -> 40 + 2);
        ft.run();
        System.out.println(ft.get());
        System.out.println(ft.isDone());

        // executor-parameterized overload (executor ignored in vjvm; a
        // run-inline executor keeps real Java's semantics identical here)
        Executor inline = Runnable::run;
        CompletableFuture<String> ex = CompletableFuture.completedFuture("z").thenApplyAsync(v -> v + "!", inline);
        System.out.println(ex.get());

        // CompletionStage-typed variable
        CompletionStage<String> cs = CompletableFuture.completedFuture("stage");
        StringBuilder csb = new StringBuilder();
        cs.thenAccept(csb::append);
        System.out.println(csb.toString());
    }
}
