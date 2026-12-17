import java.util.*;
public class Coll {
    public static void main(String[] args) {
        List<String> list = new ArrayList<>();
        list.add("alpha");
        list.add("beta");
        list.add("gamma");
        System.out.println(list.size() + " " + list.get(1) + " " + list.contains("beta"));
        System.out.println(list);
        list.remove(1);
        System.out.println(list);
        Iterator<String> it = list.iterator();
        while (it.hasNext()) {
            System.out.print(it.next() + "|");
        }
        System.out.println();
        Map<String, Integer> map = new HashMap<>();
        map.put("one", 1);
        map.put("two", 2);
        System.out.println(map.get("one") + " " + map.getOrDefault("three", 3) + " " + map.containsKey("two"));
        System.out.println(map.size());
        Set<String> set = new HashSet<>();
        set.add("a");
        set.add("a");
        set.add("b");
        System.out.println(set.size() + " " + set.contains("b"));
        List<Integer> nums = new ArrayList<>();
        nums.add(5); nums.add(1); nums.add(3); nums.add(2);
        Collections.sort(nums);
        System.out.println(nums);
        List<String> names = new ArrayList<>();
        names.add("carol"); names.add("alice"); names.add("bob");
        Collections.sort(names, (a, b) -> a.compareTo(b));
        System.out.println(names);
        int total = 0;
        for (int n : nums) { total += n; }
        System.out.println(total);
    }
}
