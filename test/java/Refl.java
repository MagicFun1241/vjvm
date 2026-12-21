import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;

public class Refl {
    public int counter;
    public static String label = "static-label";

    public Refl() {}

    public Refl(int seed) {
        this.counter = seed;
    }

    public int add(int a, int b) {
        return a + b;
    }

    public static String shout(String s) {
        return s.toUpperCase() + "!";
    }

    private int triple(int x) {
        return x * 3;
    }

    public String describe() {
        return "count=" + counter + ",label=" + label;
    }

    public static void main(String[] args) throws Exception {
        Class<?> c = Refl.class;

        // declared methods inventory
        Method[] dm = c.getDeclaredMethods();
        System.out.println("declared=" + dm.length);
        for (Method m : dm) {
            if (m.getName().equals("add") || m.getName().equals("shout")) {
                System.out.println(m);
            }
        }

        // invoke instance method with primitives (auto box/unbox)
        Object obj = c.getDeclaredConstructor().newInstance();
        Method add = c.getMethod("add", int.class, int.class);
        Object r = add.invoke(obj, 3, 4);
        System.out.println("add=" + r + " " + r.getClass().getSimpleName());

        // static method invoke (null receiver)
        Method shout = c.getMethod("shout", String.class);
        System.out.println("shout=" + shout.invoke(null, "hey"));

        // private method via setAccessible
        Method triple = c.getDeclaredMethod("triple", int.class);
        triple.setAccessible(true);
        System.out.println("triple=" + triple.invoke(obj, 5));

        // fields: get/set instance + static
        Field f = c.getField("counter");
        f.set(obj, 99);
        Field fl = c.getField("label");
        System.out.println("static=" + fl.get(null));
        fl.set(null, "changed");
        System.out.println("static=" + fl.get(null));

        // constructor with args
        Constructor<?> ctor = c.getDeclaredConstructor(int.class);
        Object seeded = ctor.newInstance(21);
        Method get = c.getMethod("describe");
        System.out.println(get.invoke(seeded));

        // modifiers
        System.out.println("public=" + Modifier.isPublic(add.getModifiers())
            + " static=" + Modifier.isStatic(shout.getModifiers())
            + " priv=" + Modifier.isPrivate(triple.getModifiers()));

        // inherited public method via getMethod
        Method ts = c.getMethod("toString");
        System.out.println("inherited=" + ((String) ts.invoke(obj)).startsWith("Refl"));

        // parameter/return types
        System.out.println("ret=" + add.getReturnType().getName()
            + " p0=" + add.getParameterTypes()[0].getName()
            + " declaring=" + add.getDeclaringClass().getSimpleName());

        // NoSuchMethodException
        try {
            c.getMethod("nope");
            System.out.println("found?");
        } catch (NoSuchMethodException e) {
            System.out.println("nsme ok");
        }
    }
}
