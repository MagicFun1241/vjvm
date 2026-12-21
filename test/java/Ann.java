import java.lang.annotation.*;
import java.lang.reflect.Method;

@Retention(RetentionPolicy.RUNTIME)
@Target({ElementType.METHOD, ElementType.TYPE})
@interface Task {
    String name();
    int priority() default 5;
    String[] tags() default {};
}

@Task(name = "deploy", priority = 9, tags = {"ci", "prod"})
public class Ann {

    @Task(name = "build")
    public void run() {
    }

    public static void main(String[] args) throws Exception {
        Class<?> c = Ann.class;

        // class-level annotation
        Task t = c.getAnnotation(Task.class);
        System.out.println("name=" + t.name() + " prio=" + t.priority());

        // array element
        System.out.println("tags=" + t.tags().length + "," + t.tags()[0] + "," + t.tags()[1]);

        // default values
        Method run = c.getMethod("run");
        Task rt = run.getAnnotation(Task.class);
        System.out.println("run=" + rt.name() + " prio=" + rt.priority() + " tags=" + rt.tags().length);

        // isAnnotationPresent
        System.out.println("present=" + c.isAnnotationPresent(Task.class)
            + " absent=" + c.isAnnotationPresent(Deprecated.class));

        // getAnnotations count on method without annotations
        Method noAnno = c.getMethod("main", String[].class);
        System.out.println("mainAnno=" + noAnno.getAnnotations().length);

        System.out.println("all=" + c.getAnnotations().length);
        System.out.println("type=" + t.annotationType().getSimpleName());
    }
}
