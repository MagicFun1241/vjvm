public class Arith {
    public static void main(String[] args) {
        System.out.println(Integer.MIN_VALUE / -1);          // -2147483648
        System.out.println(Integer.MIN_VALUE % -1);          // 0
        System.out.println(-7 / 2 + " " + -7 % 2);           // -3 -1
        long big = Long.MIN_VALUE;
        System.out.println(big / -1);                        // -9223372036854775808
        System.out.println((1 << 33) + " " + (-16 >> 4) + " " + (-1 >>> 1));        // shift masking
        System.out.println((int) -1L);                       // -1
        double d = 1.5;
        System.out.println((int) d);                          // 1
        System.out.println((int) Double.NaN);                 // 0
        System.out.println((int) 1.0E100);                    // 2147483647
        float f = 0.1f;
        double dd = f;
        System.out.println((double) (float) 0.1 == 0.1f);     // true
        int neg = -5;
        System.out.println(neg >>> 28);                        // 31
        System.out.println(-7 >>> 1);                          // 2147483644
        System.out.println(0x7f7f_7f7f | 0x8080_8080);
        char c = 'A';
        c++;
        System.out.println(c);
    }
}
