// Functional reconstruction: common-cathode RGB LED with a resistor on each channel.
// Arduino Mega pins: 9 red, 10 green, 11 blue (V0.4).
const int RED_PIN = 9;
const int GREEN_PIN = 10;
const int BLUE_PIN = 11;

void color(int r, int g, int b) {
    analogWrite(RED_PIN, r);
    analogWrite(GREEN_PIN, g);
    analogWrite(BLUE_PIN, b);
}
void setup() {
    pinMode(RED_PIN, OUTPUT);
    pinMode(GREEN_PIN, OUTPUT);
    pinMode(BLUE_PIN, OUTPUT);
    color(0, 0, 0);
}
void loop() {
    color(100, 0, 0); delay(1000);
    color(0, 100, 0); delay(1000);
    color(0, 0, 100); delay(1000);
    color(100, 0, 150); delay(1000);
    color(0, 0, 0); delay(1000);
}
