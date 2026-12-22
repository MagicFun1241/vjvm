public class EnumT {
    enum Color {
        RED, GREEN, BLUE
    }

    public static void main(String[] args) {
        Color c = Color.GREEN;
        System.out.println(c.name() + " " + c.ordinal());
        System.out.println(Color.valueOf("BLUE"));
        for (Color x : Color.values()) {
            System.out.print(x + " ");
        }
        System.out.println();
        System.out.println(c == Color.GREEN);
        System.out.println(Color.values().length);

        // reflection view of enums
        try {
            Class<?> cc = Class.forName("Color");
            System.out.println("isEnum=" + cc.isEnum());
        } catch (ClassNotFoundException e) {
            System.out.println("cnfe");
        }
    }
}
