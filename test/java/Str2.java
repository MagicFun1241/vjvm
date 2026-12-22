public class Str2 {
    public static void main(String[] args) {
        // compareToIgnoreCase real per-char comparison
        System.out.println("abc".compareToIgnoreCase("Bcd"));
        System.out.println("ABC".compareToIgnoreCase("abd"));

        // regionMatches both forms
        System.out.println("Hello World".regionMatches(true, 6, "world", 0, 5));
        System.out.println("Hello World".regionMatches(false, 6, "WORLD", 0, 5));
        System.out.println("Hello World".regionMatches(6, "World", 0, 5));

        // strip variants
        String padded = "  x  ";
        System.out.println("[" + padded.stripLeading() + "][" + padded.stripTrailing() + "]");

        // subSequence
        System.out.println("abcdef".subSequence(1, 4));

        // join
        System.out.println(String.join("-", "a", "b", "c"));

        // StringBuilder delete/replace/setCharAt/indexOf
        StringBuilder sb = new StringBuilder("hello world");
        sb.delete(5, 11);
        System.out.println(sb);
        sb.append(" world");
        sb.replace(0, 5, "howdy");
        System.out.println(sb);
        sb.setCharAt(0, 'H');
        System.out.println(sb);
        System.out.println(sb.indexOf("world"));
        sb.deleteCharAt(0);
        System.out.println(sb);
    }
}
