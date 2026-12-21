import java.util.regex.Matcher;
import java.util.regex.Pattern;

public class Reg {
    public static void main(String[] args) {
        // groups + replacement
        Pattern p = Pattern.compile("(\\w+)@(\\w+)");
        Matcher m = p.matcher("mail bob@corp and sue@corp");
        while (m.find()) {
            System.out.println(m.group() + " " + m.group(1) + " " + m.group(2) + " " + m.start() + "-" + m.end());
        }
        System.out.println(p.matcher("bob@corp").replaceAll("<$2:$1>"));
        System.out.println("bob@corp sue@corp".replaceFirst("(\\w+)@", "[$1]"));

        // lazy vs greedy
        System.out.println("aab".replaceAll("a+", "X"));
        System.out.println("aaa".replaceAll("a+?", "Y"));

        // alternation + classes + ranges
        System.out.println("cat bat rat".replaceAll("(cat|bat)", "pet"));
        System.out.println("abc123".replaceAll("[a-c]", "#"));
        System.out.println("x9y".replaceAll("[^0-9]", "-"));

        // word boundary
        System.out.println("car cart card".replaceAll("\\bcar\\b", "AUTO"));

        // case insensitive + dotall + multiline
        System.out.println("Hello HELLO hello".replaceAll("(?i)hello", "yo"));
        System.out.println(Pattern.compile("a.b", Pattern.DOTALL).matcher("a\nb").matches());
        System.out.println(Pattern.compile("^b$", Pattern.MULTILINE).matcher("a\nb\nc").find());

        // split with limit and regex separators
        String[] parts = "a1b22c".split("\\d+");
        for (String s : parts) System.out.print("[" + s + "]");
        System.out.println();
        String[] lim = "x,y,z,w".split(",", 2);
        for (String s : lim) System.out.print("{" + s + "}");
        System.out.println();

        // Pattern.matches + quote
        System.out.println(Pattern.matches("\\d{3}", "123"));
        System.out.println(Pattern.matches("\\d{3}", "12"));

        // quoted literal
        System.out.println("a.c".replaceAll(Pattern.quote("."), "/"));
    }
}
