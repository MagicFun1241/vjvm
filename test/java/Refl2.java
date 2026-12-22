import java.lang.reflect.Array;
import java.lang.reflect.Field;

public class Refl2 {
    public static void main(String[] args) throws Exception {
        // Class.forName
        Class<?> c = Class.forName("java/lang/String".replace('/', '.'));
        System.out.println("forName=" + c.getName());

        // isPrimitive
        System.out.println("int.isPrim=" + int.class.isPrimitive()
            + " str.isPrim=" + String.class.isPrimitive());

        // getInterfaces on Integer
        Class<?>[] ifaces = Integer.class.getInterfaces();
        System.out.println("ifaces=" + ifaces.length);

        // Array dynamic ops
        Object arr = Array.newInstance(int.class, 3);
        Array.set(arr, 0, 7);
        Array.set(arr, 1, 8);
        Array.set(arr, 2, 9);
        System.out.println("alen=" + Array.getLength(arr));
        System.out.println("a1=" + Array.get(arr, 1));

        Object sarr = Array.newInstance(String.class, 2);
        Array.set(sarr, 0, "x");
        System.out.println("s0=" + Array.get(sarr, 0));

        // cast
        Object o = "text";
        String s = String.class.cast(o);
        System.out.println("cast=" + s.toUpperCase());
    }
}
