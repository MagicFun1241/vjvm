import java.util.*;
import java.util.Locale;

public class Probe {
    public static void main(String[] a) throws Exception {
        // commonly-hit JDK paths probe
        String s = String.format(Locale.ROOT, "%d %s %.2f %x %05d%n", 42, "hi", 3.14159, 255, 7);
        System.out.print(s);
        System.out.println("swap".replace("w", "W"));
        List<Integer> l = new ArrayList<>(List.of(3, 1, 2));
        Collections.sort(l);
        System.out.println(l);
        Map<String, Integer> m = new LinkedHashMap<>();
        m.put("a", 1);
        System.out.println(m.entrySet().size());
        try {
            Integer.parseInt("x");
        } catch (NumberFormatException e) {
            System.out.println("nfe ok");
        }
        System.out.println(Arrays.toString(new int[]{1, 2, 3}));
        System.out.println(java.util.Arrays.asList("q", "r"));
        StringBuilder sb = new StringBuilder("abc");
        sb.insert(1, "XY");
        System.out.println(sb);
        String[] parts = "a::b".split("::");
        System.out.println(parts.length + " " + parts[1]);
        System.out.println("abc".matches("a.c"));
        System.out.println("a1b2".replaceAll("\\d", "#"));
        System.out.println("  x  ".strip() + "|" + "ABC".toLowerCase());
        System.out.println(Integer.toHexString(255) + " " + Integer.parseInt("-42"));
        System.out.println(Character.isDigit('7') + " " + Character.toUpperCase('q'));
        double d = Math.pow(2, 10);
        System.out.println(d + " " + Math.floorMod(-7, 3));
    }
}
