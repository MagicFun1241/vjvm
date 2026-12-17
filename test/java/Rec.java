public record Rec(int x, int y, String name) {
    public double dist() { return Math.sqrt(x * x + y * y); }
}
class RecMain {
    public static void main(String[] args) {
        Rec r = new Rec(3, 4, "point");
        System.out.println(r.x() + " " + r.y() + " " + r.name());
        System.out.println(r.dist());
        System.out.println(r);
        System.out.println(r.hashCode());
        Rec r2 = new Rec(3, 4, "point");
        System.out.println(r.equals(r2));
        System.out.println(r.equals(new Rec(1, 2, "other")));
    }
}
