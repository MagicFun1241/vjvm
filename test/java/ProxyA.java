import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.List;

public class ProxyA {
    interface Greeter {
        String greet(String name);

        int add(int a, int b);

        void ping();
    }

    static class Rec implements InvocationHandler {
        final List<String> calls = new ArrayList<>();

        public Object invoke(Object proxy, Method method, Object[] args) {
            calls.add(method.getName());
            if (method.getName().equals("greet")) {
                return "hi " + args[0];
            }
            if (method.getName().equals("add")) {
                return (Integer) args[0] + (Integer) args[1];
            }
            return null;
        }
    }

    public static void main(String[] args) {
        Rec rec = new Rec();
        Greeter g = (Greeter) Proxy.newProxyInstance(
            ProxyA.class.getClassLoader(),
            new Class<?>[]{Greeter.class},
            rec);
        System.out.println(g.greet("bob"));
        System.out.println(g.add(2, 3));
        g.ping();
        System.out.println(rec.calls.toString());
        System.out.println(Proxy.isProxyClass(g.getClass()));
        System.out.println(Proxy.getInvocationHandler(g) == rec);
    }
}
