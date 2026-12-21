import java.util.Arrays;
import java.util.List;
import java.util.ArrayList;
import java.util.Map;
import java.util.Optional;
import java.util.stream.Collectors;
import java.util.stream.IntStream;
import java.util.stream.Stream;

public class Strm {
    public static void main(String[] args) {
        List<String> names = new ArrayList<>();
        names.add("alice");
        names.add("bob");
        names.add("carol");
        names.add("dave");

        // filter + map + collect(toList)
        List<String> shortNames = names.stream()
            .filter(n -> n.length() <= 4)
            .map(n -> n.toUpperCase())
            .collect(Collectors.toList());
        System.out.println(shortNames);

        // collect(toMap)
        Map<String, Integer> lens = names.stream()
            .collect(Collectors.toMap(n -> n, n -> n.length()));
        System.out.println("lens=" + lens.get("alice") + "," + lens.get("dave"));

        // groupingBy
        Map<Integer, List<String>> byLen = names.stream()
            .collect(Collectors.groupingBy(n -> n.length()));
        System.out.println("byLen2=" + byLen.get(4).size() + " byLen3=" + byLen.get(3).size());

        // joining
        System.out.println(names.stream().collect(Collectors.joining("|")));
        System.out.println(names.stream().collect(Collectors.joining("-", "<", ">")));

        // lazy proof: map has side effects, findFirst must trigger only one
        int[] touches = {0};
        Optional<String> first = names.stream()
            .map(n -> { touches[0]++; return n; })
            .findFirst();
        System.out.println("lazy=" + (touches[0] == 1) + " first=" + first.get());

        // short-circuit anyMatch
        System.out.println("any=" + names.stream().anyMatch(n -> n.startsWith("bo")));

        // sorted with comparator semantics (natural order here)
        List<String> sorted = names.stream()
            .sorted()
            .collect(Collectors.toList());
        System.out.println(sorted);

        // distinct + limit + skip
        List<String> dup = new ArrayList<>();
        dup.add("x");
        dup.add("x");
        dup.add("y");
        System.out.println(dup.stream().distinct().collect(Collectors.toList()));
        System.out.println(dup.stream().limit(1).collect(Collectors.toList()));
        System.out.println(dup.stream().skip(1).collect(Collectors.toList()));

        // IntStream
        System.out.println(IntStream.range(1, 5).sum());
        System.out.println(IntStream.rangeClosed(1, 4).average().getAsDouble());
        System.out.println(IntStream.range(0, 4).toArray().length);
        System.out.println(IntStream.range(1, 6).boxed().collect(Collectors.toList()).size());
        System.out.println(IntStream.range(1, 100).limit(3).sum());

        // Arrays.stream + flatMap-ish via concat
        int[] arr = {5, 2, 8};
        System.out.println(Arrays.stream(arr).sum());
        System.out.println(Arrays.stream(arr).min().getAsInt());

        // Optional orElse
        System.out.println(names.stream().filter(n -> n.length() > 50).findFirst().orElse("none"));

        // takeWhile equivalent on ref stream
        System.out.println(names.stream().filter(n -> !n.isEmpty()).count());

        // HashSet stream
        java.util.Set<String> set = new java.util.HashSet<>();
        set.add("a");
        set.add("b");
        System.out.println(set.stream().count());
    }
}
