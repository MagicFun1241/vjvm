public class Bench {
    int acc;
    static int sacc;

    int step(int x) {
        return x + 1;
    }

    int stepVirtual(int x) {
        return acc += step(x);
    }

    void churn(int n) {
        for (int i = 0; i < n; i++) {
            acc = acc + i;
            sacc = sacc ^ i;
        }
    }

    void calls(int n) {
        for (int i = 0; i < n; i++) {
            acc = stepVirtual(i);
        }
    }

    String concat(int n) {
        String s = "";
        for (int i = 0; i < n; i++) {
            s = s + "x";
        }
        return s.length() > 100 ? "long" : s;
    }

    public static void main(String[] args) {
        Bench b = new Bench();
        long t0 = System.currentTimeMillis();
        b.churn(2000000);
        b.calls(200000);
        String s = b.concat(200);
        long t1 = System.currentTimeMillis();
        System.out.println("acc=" + b.acc + " sacc=" + sacc + " ms=" + (t1 - t0) + " len=" + s.length());
    }
}
