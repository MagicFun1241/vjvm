public class T2 {
    public static void main(String[] a) {
        RuntimeException e = new RuntimeException("x");
        System.out.println(e.getMessage());
        try {
            throw new RuntimeException("y");
        } catch (RuntimeException ex) {
            System.out.println(ex.getMessage());
        }
    }
}
